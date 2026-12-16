//! Website statistics are never converted to works or passed to the content catalog.
use super::{ProgressStore, Request, Result, SourceFailure as Failure, SourceService};
use regex::Regex;
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, sync::Arc, time::Duration};
use url::Url;

const MAX: usize = 4 * 1024 * 1024;
const SAFE: i64 = 9_007_199_254_740_991;
const GENERAL: &[&str] = &["science", "education", "reference"];
const ADULT: &[&str] = &[
    "adult",
    "adult_video",
    "adult_comics",
    "adult_audio",
    "adult_fiction",
];

#[derive(Serialize, Deserialize, PartialEq, Debug)]
#[serde(deny_unknown_fields)]
struct Row {
    rank: i64,
    domain: String,
    #[serde(
        default,
        deserialize_with = "integer",
        skip_serializing_if = "Option::is_none"
    )]
    change: Option<i64>,
}
fn integer<'de, D: serde::Deserializer<'de>>(de: D) -> std::result::Result<Option<i64>, D::Error> {
    i64::deserialize(de).map(Some)
}
#[derive(Deserialize, Serialize, Debug)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Snapshot {
    schema_version: u8,
    provider: String,
    category: String,
    region: String,
    period: String,
    rows: Vec<Row>,
}
#[derive(Default, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
struct Filter {
    category: String,
    region: String,
    period: String,
    provider: String,
}

fn check(req: &Request) -> Result<()> {
    if req.cancelled.is_cancelled() {
        Err(Failure::Cancelled)
    } else {
        Ok(())
    }
}
fn category(s: &str, adult: bool) -> bool {
    (if adult { ADULT } else { GENERAL }).contains(&s)
}
fn domain(s: &str) -> Result<String> {
    let s = s.strip_suffix('.').unwrap_or(s);
    let valid = s.is_ascii()
        && s.len() <= 253
        && s.contains('.')
        && s.split('.').all(|p| {
            (1..=63).contains(&p.len())
                && !p.starts_with('-')
                && !p.ends_with('-')
                && p.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
        })
        && s.rsplit('.')
            .next()
            .is_some_and(|p| p.len() >= 2 && p.bytes().all(|c| c.is_ascii_alphabetic()));
    if !valid {
        return Err(Failure::Parse);
    }
    let normalized = s.to_ascii_lowercase();
    if ["local", "localhost", "internal", "onion"]
        .contains(&normalized.rsplit('.').next().unwrap_or(""))
    {
        return Err(Failure::Parse);
    }
    Ok(normalized)
}
fn field(s: &str, re: &str) -> bool {
    Regex::new(re).unwrap().is_match(s)
}
fn period(s: &str) -> bool {
    !s.starts_with("0000") && field(s, r"^[0-9]{4}-(0[1-9]|1[0-2])$")
}
fn region(s: &str) -> bool {
    s == "global" || (s.len() == 2 && s.bytes().all(|b| b.is_ascii_uppercase()))
}

// Only the contracted inert table fragment. No DOM execution, external entities or embedded links.
fn table(s: &str, req: &Request) -> Result<Snapshot> {
    let head=Regex::new(r#"^<table\s+data-version="([12])"\s+data-provider="([a-z0-9_-]+)"\s+data-category="([a-z_]+)"\s+data-region="([A-Za-z]+)"\s+data-period="([0-9-]+)">"#).unwrap();
    let h = head.captures(s).ok_or(Failure::Parse)?;
    let mut body = s[h[0].len()..]
        .strip_suffix("</table>")
        .ok_or(Failure::Parse)?
        .trim();
    let row=Regex::new(r"^<tr>\s*<td>([0-9]+)</td>\s*<td>([A-Za-z0-9.-]+)</td>(?:\s*<td>([+-]?[0-9]+)</td>)?\s*</tr>").unwrap();
    let mut rows = Vec::new();
    while !body.is_empty() {
        check(req)?;
        if rows.len() >= 10000 {
            return Err(Failure::Parse);
        }
        let r = row.captures(body).ok_or(Failure::Parse)?;
        rows.push(Row {
            rank: r[1].parse().map_err(|_| Failure::Parse)?,
            domain: r[2].into(),
            change: r
                .get(3)
                .map(|v| v.as_str().parse())
                .transpose()
                .map_err(|_| Failure::Parse)?,
        });
        body = body[r[0].len()..].trim_start();
    }
    Ok(Snapshot {
        schema_version: h[1].parse().map_err(|_| Failure::Parse)?,
        provider: h[2].into(),
        category: h[3].into(),
        region: h[4].into(),
        period: h[5].into(),
        rows,
    })
}
fn parse(input: &str, adult: bool, req: &Request) -> Result<Snapshot> {
    check(req)?;
    if input.len() > MAX {
        return Err(Failure::Parse);
    }
    let s = input.trim_start_matches('\u{feff}').trim();
    let mut data: Snapshot = if s.starts_with('<') {
        table(s, req)?
    } else {
        serde_json::from_str(s).map_err(|_| Failure::Parse)?
    };
    if data.schema_version != if adult { 2 } else { 1 }
        || !category(&data.category, adult)
        || !field(&data.provider, r"^[a-z0-9_-]{1,64}$")
        || !period(&data.period)
        || !region(&data.region)
        || !(1..=10000).contains(&data.rows.len())
    {
        return Err(Failure::Parse);
    }
    let mut unique = BTreeMap::new();
    for mut r in data.rows {
        check(req)?;
        if !(1..=SAFE).contains(&r.rank) || r.change.is_some_and(|x| !(-SAFE..=SAFE).contains(&x)) {
            return Err(Failure::Parse);
        }
        r.domain = domain(&r.domain)?;
        if let Some(old) = unique.get(&r.domain) {
            if old != &r {
                return Err(Failure::Parse);
            }
        } else {
            unique.insert(r.domain.clone(), r);
        }
    }
    data.rows = unique.into_values().collect();
    Ok(data)
}
fn storage<T>(_: T) -> Failure {
    Failure::Storage
}

fn address(raw: &str) -> Result<(Url, String)> {
    let url = Url::parse(raw).map_err(|_| Failure::Configuration)?;
    let host = url.host_str().ok_or(Failure::Configuration)?;
    if !park_net::public_https(&url)
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
        || raw.len() > 2048
        || host.ends_with('.')
        || host == "similarweb.com"
        || host.ends_with(".similarweb.com")
    {
        return Err(Failure::Configuration);
    }
    let host = domain(host).map_err(|_| Failure::Configuration)?;
    Ok((url, host))
}
fn fetch(service: &SourceService, raw: &str, req: &Request) -> Result<(String, String)> {
    let (url, host) = address(raw)?;
    let routes = &service.routes;
    let session = routes
        .sessions
        .partition("website_statistics", park_net::Purpose::Media)
        .map_err(storage)?;
    let request = park_net::Request {
        url,
        method: "GET".parse().map_err(storage)?,
        headers: Default::default(),
        connect_address: None,
        body: None,
        follow_redirects: false,
    };
    let response = routes
        .runtime
        .block_on(routes.transport.execute(
            &session,
            std::slice::from_ref(&host),
            request,
            MAX,
            Duration::from_secs(15),
            &req.cancelled,
        ))
        .map_err(|e| match e {
            park_net::Error::Cancelled => Failure::Cancelled,
            park_net::Error::Timeout => Failure::Timeout,
            park_net::Error::Network => Failure::Network,
            _ => Failure::Unavailable,
        })?;
    if response.status.as_u16() != 200 {
        return Err(Failure::Unavailable);
    }
    let mime = response
        .headers
        .get("content-type")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.split(';').next())
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    let text = std::str::from_utf8(&response.body)
        .map_err(|_| Failure::Parse)?
        .trim_start_matches('\u{feff}')
        .trim();
    if !(mime == "text/html" && text.starts_with("<table")
        || mime == "application/json" && text.starts_with('{'))
    {
        return Err(Failure::Parse);
    }
    Ok((text.to_owned(), host))
}

fn open(store: &ProgressStore) -> Result<Connection> {
    let dir = store
        .root
        .parent()
        .ok_or(Failure::Storage)?
        .join("website-statistics");
    std::fs::create_dir_all(&dir).map_err(storage)?;
    let file = dir.join("directory.sqlite");
    if dir.is_symlink() || file.is_symlink() {
        return Err(Failure::Storage);
    }
    let db = Connection::open(file).map_err(storage)?;
    db.busy_timeout(Duration::from_secs(3)).map_err(storage)?;
    db.execute_batch("PRAGMA foreign_keys=ON;
        PRAGMA secure_delete=ON;
        CREATE TABLE IF NOT EXISTS provider(id INTEGER PRIMARY KEY,adult INTEGER NOT NULL,name TEXT NOT NULL,UNIQUE(adult,name));
        CREATE TABLE IF NOT EXISTS snapshot(id INTEGER PRIMARY KEY,source INTEGER NOT NULL REFERENCES provider ON DELETE CASCADE,
            category TEXT NOT NULL,region TEXT NOT NULL,period TEXT NOT NULL,digest TEXT NOT NULL,updated INTEGER NOT NULL,
            UNIQUE(source,category,region,period,digest));
        CREATE TABLE IF NOT EXISTS current(source INTEGER NOT NULL REFERENCES provider ON DELETE CASCADE,
            category TEXT NOT NULL,region TEXT NOT NULL,period TEXT NOT NULL,sid INTEGER NOT NULL REFERENCES snapshot ON DELETE CASCADE,
            PRIMARY KEY(source,category,region,period));
        CREATE TABLE IF NOT EXISTS website(sid INTEGER NOT NULL REFERENCES snapshot ON DELETE CASCADE,
            domain TEXT NOT NULL,rank INTEGER NOT NULL,delta INTEGER,PRIMARY KEY(sid,domain));
        CREATE INDEX IF NOT EXISTS website_order ON website(sid,rank,domain);
        CREATE TABLE IF NOT EXISTS sync(id INTEGER PRIMARY KEY,adult INTEGER NOT NULL,sid INTEGER,result TEXT NOT NULL,stamp INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS preference(adult INTEGER PRIMARY KEY,filters TEXT NOT NULL);").map_err(storage)?;
    Ok(db)
}
fn log(db: &Connection, adult: bool, id: Option<i64>, status: &str) -> Result<()> {
    db.execute(
        "INSERT INTO sync(adult,sid,result,stamp) VALUES(?,?,?,unixepoch())",
        params![adult, id, status],
    )
    .map_err(storage)?;
    db.execute("DELETE FROM sync WHERE adult=? AND id NOT IN (SELECT id FROM sync WHERE adult=? ORDER BY id DESC LIMIT 100)",params![adult,adult]).map_err(storage)?;
    Ok(())
}
fn commit(db: &mut Connection, adult: bool, s: Snapshot, req: &Request) -> Result<()> {
    let digest = format!(
        "{:x}",
        Sha256::digest(serde_json::to_vec(&s.rows).map_err(storage)?)
    );
    let tx = db
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(storage)?;
    tx.execute(
        "INSERT OR IGNORE INTO provider(adult,name) VALUES(?,?)",
        params![adult, s.provider],
    )
    .map_err(storage)?;
    let source: i64 = tx
        .query_row(
            "SELECT id FROM provider WHERE adult=? AND name=?",
            params![adult, s.provider],
            |r| r.get(0),
        )
        .map_err(storage)?;
    let args = params![source, s.category, s.region, s.period, digest];
    let inserted=tx.execute("INSERT OR IGNORE INTO snapshot(source,category,region,period,digest,updated) VALUES(?,?,?,?,?,unixepoch())",args).map_err(storage)?;
    let id:i64=tx.query_row("SELECT id FROM snapshot WHERE source=? AND category=? AND region=? AND period=? AND digest=?",args,|r|r.get(0)).map_err(storage)?;
    if inserted == 1 {
        let mut stmt = tx
            .prepare("INSERT INTO website(sid,domain,rank,delta) VALUES(?,?,?,?)")
            .map_err(storage)?;
        for row in s.rows {
            check(req)?;
            stmt.execute(params![id, row.domain, row.rank, row.change])
                .map_err(storage)?;
        }
    } else {
        tx.execute("UPDATE snapshot SET updated=unixepoch() WHERE id=?", [id])
            .map_err(storage)?;
    }
    tx.execute("INSERT INTO current VALUES(?,?,?,?,?) ON CONFLICT(source,category,region,period) DO UPDATE SET sid=excluded.sid",
        params![source,s.category,s.region,s.period,id]).map_err(storage)?;
    log(
        &tx,
        adult,
        Some(id),
        if inserted == 1 {
            "updated"
        } else {
            "unchanged"
        },
    )?;
    check(req)?;
    tx.commit().map_err(storage)
}

#[uniffi::export]
impl ProgressStore {
    /// With a service the input is a user-approved public snapshot endpoint. Without it the input is a file.
    pub fn sync_website_statistics(
        &self,
        adult: bool,
        approved: bool,
        input: String,
        remote: Option<Arc<SourceService>>,
        request: Arc<Request>,
    ) -> Result<()> {
        if !approved {
            return Err(Failure::ConfirmationRequired);
        }
        check(&request)?;
        let mut db = open(self)?;
        let result = (|| {
            let (text, host) = match remote {
                Some(s) => fetch(&s, &input, &request)?,
                None => (input, String::new()),
            };
            let mut s = parse(&text, adult, &request)?;
            if !host.is_empty() {
                s.provider.push('@');
                s.provider.push_str(&host);
            }
            commit(&mut db, adult, s, &request)
        })();
        if let Err(ref e) = result {
            let code = match e {
                Failure::Cancelled => "cancelled",
                Failure::Network | Failure::Timeout => "network",
                Failure::Parse => "parse",
                Failure::Storage => "storage",
                _ => "rejected",
            };
            let _ = log(&db, adult, None, code);
        }
        result
    }

    pub fn clear_website_statistics(&self, adult: bool) -> Result<()> {
        let mut db = open(self)?;
        let tx = db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(storage)?;
        for sql in [
            "DELETE FROM provider WHERE adult=?",
            "DELETE FROM preference WHERE adult=?",
            "DELETE FROM sync WHERE adult=?",
        ] {
            tx.execute(sql, [adult]).map_err(storage)?;
        }
        tx.commit().map_err(storage)
    }

    pub fn website_statistics(
        &self,
        adult: bool,
        filters: Option<String>,
        offset: u32,
        request: Arc<Request>,
    ) -> Result<String> {
        check(&request)?;
        let mut db = open(self)?;
        let tx = db.transaction().map_err(storage)?;
        let saved = tx
            .query_row(
                "SELECT filters FROM preference WHERE adult=?",
                [adult],
                |r| r.get::<_, String>(0),
            )
            .optional()
            .map_err(storage)?;
        let explicit = filters.is_some();
        let f: Filter = serde_json::from_str(&filters.or(saved).unwrap_or_else(|| "{}".into()))
            .map_err(|_| Failure::Configuration)?;
        if !f.category.is_empty() && !category(&f.category, adult)
            || !f.region.is_empty() && !region(&f.region)
            || !f.period.is_empty() && !period(&f.period)
            || f.provider.len() > 320
        {
            return Err(Failure::Configuration);
        }
        let mut options = Vec::new();
        {
            let mut stmt=tx.prepare("SELECT DISTINCT name,category,region,period FROM current JOIN provider ON provider.id=current.source WHERE adult=? ORDER BY period DESC,name,category,region").map_err(storage)?;
            let mut entries = stmt.query([adult]).map_err(storage)?;
            while let Some(r) = entries.next().map_err(storage)? {
                check(&request)?;
                options.push(json!({"provider":r.get::<_,String>(0).map_err(storage)?,"category":r.get::<_,String>(1).map_err(storage)?,
                    "region":r.get::<_,String>(2).map_err(storage)?,"period":r.get::<_,String>(3).map_err(storage)?}));
            }
        }
        if !f.provider.is_empty() && !options.iter().any(|o| o["provider"] == f.provider) {
            return Err(Failure::Configuration);
        }
        let mut items = Vec::new();
        {
            let mut stmt=tx.prepare("SELECT p.name,c.category,c.region,c.period,w.rank,w.domain,w.delta,s.updated
             FROM current c JOIN provider p ON p.id=c.source JOIN snapshot s ON s.id=c.sid JOIN website w ON w.sid=s.id
             WHERE p.adult=?1 AND (?2='' OR c.category=?2) AND (?3='' OR c.region=?3) AND (?4='' OR p.name=?4)
             AND c.period=COALESCE(NULLIF(?5,''),(SELECT max(t.period) FROM current t WHERE t.source=c.source AND t.category=c.category AND t.region=c.region))
             ORDER BY c.period DESC,p.name,c.category,c.region,w.rank,w.domain LIMIT 101 OFFSET ?6").map_err(storage)?;
            let mut rows = stmt
                .query(params![
                    adult, f.category, f.region, f.provider, f.period, offset
                ])
                .map_err(storage)?;
            while let Some(r) = rows.next().map_err(storage)? {
                check(&request)?;
                items.push(json!({"provider":r.get::<_,String>(0).map_err(storage)?,"category":r.get::<_,String>(1).map_err(storage)?,
                    "region":r.get::<_,String>(2).map_err(storage)?,"period":r.get::<_,String>(3).map_err(storage)?,
                    "rank":r.get::<_,i64>(4).map_err(storage)?,"domain":r.get::<_,String>(5).map_err(storage)?,
                    "change":r.get::<_,Option<i64>>(6).map_err(storage)?,"updated":r.get::<_,i64>(7).map_err(storage)?}));
            }
        }
        let more = items.len() > 100;
        items.truncate(100);
        if explicit && offset == 0 {
            tx.execute("INSERT INTO preference VALUES(?,?) ON CONFLICT(adult) DO UPDATE SET filters=excluded.filters",
               params![adult,serde_json::to_string(&f).map_err(storage)?]).map_err(storage)?;
        }
        let last = tx
            .query_row(
                "SELECT result FROM sync WHERE adult=? ORDER BY id DESC LIMIT 1",
                [adult],
                |r| r.get::<_, String>(0),
            )
            .optional()
            .map_err(storage)?;
        check(&request)?;
        tx.commit().map_err(storage)?;
        Ok(json!({"filters":f,"options":options,"rows":items,"more":more,"last":last}).to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const JSON: &str = r#"{"schemaVersion":1,"provider":"fixture","category":"science","region":"global","period":"2026-11","rows":[{"rank":7,"domain":"Example.org.","change":-3}]}"#;
    const HTML: &str = r#"<table data-version="2" data-provider="fixture" data-category="adult" data-region="US" data-period="2026-11">
      <tr><td>1</td><td>Example.org</td><td>+2</td></tr>
      <tr><td>1</td><td>b.example.org</td></tr></table>"#;
    fn read(s: &ProgressStore, a: bool, f: Option<&str>, offset: u32) -> serde_json::Value {
        serde_json::from_str(
            &s.website_statistics(a, f.map(String::from), offset, Request::new())
                .unwrap(),
        )
        .unwrap()
    }
    fn write(s: &ProgressStore, a: bool, data: &str) -> Result<()> {
        s.sync_website_statistics(a, true, data.into(), None, Request::new())
    }
    #[test]
    fn scopes_format_and_limits() {
        let r = Request::new();
        assert_eq!(
            parse(JSON, false, &r).unwrap().rows[0].domain,
            "example.org"
        );
        let rows = parse(HTML, true, &r).unwrap().rows;
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[1].change, Some(2));
        for bad in [
            HTML.to_owned(),
            JSON.replace("2026", "0000"),
            JSON.replace("global", "xx"),
            JSON.replace("-3", "null"),
            JSON.replace("-3", "9007199254740992"),
            JSON.replace("Example.org.", "127.0.0.1"),
            JSON.replace("Example.org.", "x.local"),
            JSON.replace("Example.org.", "a.b.org.."),
            JSON.replace("7", "0"),
            JSON.replace("rank", "position"),
            JSON.replace("science", "adult"),
            " ".repeat(MAX + 1),
        ] {
            assert!(parse(&bad, false, &r).is_err());
        }
        for bad in [
            JSON.to_owned(),
            HTML.replace("tr>", "th>"),
            HTML.replace("+2", ""),
            HTML.replace("Example.org", "<script>"),
            HTML.replace("adult", "science"),
        ] {
            assert!(parse(&bad, true, &r).is_err());
        }
    }
    #[test]
    fn no_implicit_access() {
        for u in [
            "http://example.org",
            "https://user@example.org",
            "https://example.org?key=demo",
            "https://127.0.0.1",
            "https://localhost",
            "https://api.similarweb.com",
            "https://example.org/#x",
        ] {
            assert!(address(u).is_err());
        }
        assert!(address("https://example.org/data").is_ok());
        let temp = tempfile::tempdir().unwrap();
        let store = ProgressStore::open_fixture(temp.path().to_str().unwrap().into()).unwrap();
        assert!(matches!(
            store.sync_website_statistics(false, false, JSON.into(), None, Request::new()),
            Err(Failure::ConfirmationRequired)
        ));
        let req = Request::new();
        req.cancel();
        assert!(matches!(
            store.sync_website_statistics(false, true, JSON.into(), None, req),
            Err(Failure::Cancelled)
        ));
        assert!(!temp.path().join("website-statistics").exists());
    }
    #[test]
    fn repeat_revision_failure_rollback() {
        let temp = tempfile::tempdir().unwrap();
        let store = ProgressStore::open_fixture(temp.path().to_str().unwrap().into()).unwrap();
        write(&store, false, JSON).unwrap();
        let duplicate = JSON.replace("}]", r#"},{"rank":7,"domain":"example.org","change":-3}]"#);
        write(&store, false, &duplicate).unwrap();
        assert_eq!(read(&store, false, None, 0)["last"], "unchanged");
        let db = open(&store).unwrap();
        let count = || {
            db.query_row("SELECT count(*) FROM snapshot", [], |r| r.get::<_, i64>(0))
                .unwrap()
        };
        assert_eq!(count(), 1);
        write(&store, false, &JSON.replace("-3", "4")).unwrap();
        assert_eq!(count(), 2);
        assert!(write(
            &store,
            false,
            &duplicate.replace(
                "7,\"domain\":\"example.org\"",
                "6,\"domain\":\"example.org\""
            )
        )
        .is_err());
        db.execute_batch("CREATE TRIGGER inject BEFORE INSERT ON website WHEN NEW.domain='z.example.org' BEGIN SELECT RAISE(ABORT,'test'); END;").unwrap();
        assert!(matches!(
            write(
                &store,
                false,
                &duplicate.replace("example.org", "z.example.org")
            ),
            Err(Failure::Storage)
        ));
        let p = read(&store, false, None, 0);
        assert_eq!(p["last"], "storage");
        assert_eq!(p["rows"][0]["change"], 4);
        assert_eq!(count(), 2);
        assert_eq!(
            db.query_row("SELECT count(*) FROM website", [], |r| r.get::<_, i64>(0))
                .unwrap(),
            2
        );
    }
    #[test]
    fn reopen_preferences_history_and_clear() {
        let temp = tempfile::tempdir().unwrap();
        let start = || ProgressStore::open_fixture(temp.path().to_str().unwrap().into()).unwrap();
        let store = start();
        write(&store, true, HTML).unwrap();
        write(&store, false, JSON).unwrap();
        write(&store, false, &JSON.replace("2026-11", "2026-10")).unwrap();
        assert_eq!(read(&store, false, None, 0)["rows"][0]["period"], "2026-11");
        read(
            &store,
            false,
            Some(
                r#"{"period":"2026-10","category":"science","provider":"fixture","region":"global"}"#,
            ),
            0,
        );
        drop(store);
        let store = start();
        assert_eq!(read(&store, false, None, 0)["rows"][0]["period"], "2026-10");
        assert!(store
            .website_statistics(
                true,
                Some(r#"{"category":"science"}"#.into()),
                0,
                Request::new()
            )
            .is_err());
        store.clear_website_statistics(false).unwrap();
        let p = read(&store, false, None, 0);
        assert_eq!(p["rows"], json!([]));
        assert_eq!(p["filters"]["period"], "");
        assert!(p["last"].is_null());
        assert_eq!(
            read(&store, true, None, 0)["rows"]
                .as_array()
                .unwrap()
                .len(),
            2
        );
    }
    #[test]
    fn pages_keep_original_ranks() {
        let temp = tempfile::tempdir().unwrap();
        let store = ProgressStore::open_fixture(temp.path().to_str().unwrap().into()).unwrap();
        let mut data: serde_json::Value = serde_json::from_str(JSON).unwrap();
        data["rows"] = json!((1..=101)
            .map(|i| json!({"rank":i*3,"domain":format!("s{i}.example.org")}))
            .collect::<Vec<_>>());
        write(&store, false, &data.to_string()).unwrap();
        let p = read(&store, false, None, 0);
        assert_eq!(p["rows"].as_array().unwrap().len(), 100);
        assert_eq!(p["more"], true);
        let p = read(&store, false, None, 100);
        assert_eq!(p["rows"][0]["rank"], 303);
        assert_eq!(p["more"], false);
    }
}
