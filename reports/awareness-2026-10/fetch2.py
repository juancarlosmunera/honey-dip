import json, re, sys, collections
sys.argv = ["x", "data.json"]
exec(open("fetch.py").read().split("out = {}")[0])  # reuse es(), q(), buckets(), constants
d = json.load(open("data.json"))

r = es({"size": 0, "query": q({"term": {"type.keyword": "Cowrie"}}, {"term": {"eventid.keyword": "cowrie.command.input"}}),
        "track_total_hits": True, "aggs": {"c": {"terms": {"field": "input.keyword", "size": 5000}},
                                            "s": {"cardinality": {"field": "session.keyword"}}}})
cmds = buckets(r, "c")
d["commands_total"] = r["hits"]["total"]["value"]
d["command_sessions"] = r["aggregations"]["s"]["value"]
stages = [
    ("Fingerprint the system", r"uname|/proc/version|os-release|/proc/cpuinfo|nproc|lscpu|free -|df -|whoami|^id$|hostname|w$|uptime"),
    ("Check for download tools", r"command -v|which |type (curl|wget)|busybox$|^enable$|^system$|^sh$|^bash$|^shell$"),
    ("Botnet self-check (Mirai family)", r"busybox [A-Z]{4,}|BOTNET|ECCHI|MIRAI"),
    ("Steal credentials / users", r"/etc/passwd|/etc/shadow|\.ssh/|authorized_keys|history"),
    ("Plant SSH keys / pivot", r"PRIVATE KEY|StrictHostKeyChecking|key\.ppk|ssh-(rsa|ed25519)|^[A-Za-z0-9+/=]{40,}$"),
    ("Download & run malware", r"wget |curl |tftp |ftpget|chmod \+x|\./[a-z0-9]|/tmp/|/dev/shm|/var/tmp"),
    ("Hide tracks / kill rivals", r"rm -rf|history -c|pkill|kill -9|crontab|iptables|ufw"),
    ("Obfuscated payloads", r"\\x[0-9a-fA-F]{2}|base64"),
]
cnt = collections.Counter(); other = 0
for c, n in cmds:
    for name, pat in stages:
        if re.search(pat, c):
            cnt[name] += n; break
    else:
        other += n
d["command_stages"] = [(name, cnt[name]) for name, _ in stages]
d["command_other"] = other

r = es({"size": 0, "query": q(), "aggs": {"c": {"cardinality": {"field": "geoip.country_name.keyword"}}}})
d["countries_total"] = r["aggregations"]["c"]["value"]

web = json.load(open("web_all.json"))["aggregations"]
paths = collections.Counter()
for k in ("p", "u", "url"):
    for b in web[k]["buckets"]:
        key = re.sub(r"^https?://[^/]+", "", b["key"])
        if not key.startswith("/data/"):
            paths[key] += b["doc_count"]
cats = [
    ("Leaked secrets (.env, .git, cloud keys)", r"\.env|\.git/|\.aws|credentials|config\.(json|php|yml)|\.dockerenv|\.circleci|env\.(dev|prod|js)|secrets?|\.npmrc|\.ssh"),
    ("PHPUnit RCE  (CVE-2017-9841)", r"eval-stdin\.php"),
    ("PHP-CGI injection  (CVE-2024-4577)", r"allow_url_include|auto_prepend_file"),
    ("Apache path traversal  (CVE-2021-41773)", r"%%32%65|\.%2e|%2e%2e|cgi-bin/\.\."),
    ("Hikvision camera RCE  (CVE-2021-36260)", r"/SDK/webLanguage"),
    ("AI agent / MCP endpoints", r"^/(api/)?mcp|^/sse"),
    ("WordPress logins & APIs", r"wp-|xmlrpc"),
    ("PHP info / admin panels", r"phpinfo|_info\.php|/admin|phpmyadmin|GetPhpInfo"),
    ("GitLab / dev tooling recon", r"/users/sign_in|/help/|/api/v4|/-/"),
]
wc = collections.Counter(); wother = 0
for p, n in paths.items():
    for name, pat in cats:
        if re.search(pat, p, re.I):
            wc[name] += n; break
    else:
        wother += n
d["web_categories"] = [(name, wc[name]) for name, _ in cats]
d["web_other"] = wother
d.pop("commands_raw", None)  # raw attacker input never leaves this pass
json.dump(d, open("data.json", "w"), indent=1)
print("commands", d["commands_total"], "sessions", d["command_sessions"]); print(d["command_stages"], "other", other)
print("countries", d["countries_total"]); print(d["web_categories"], "other", wother)
