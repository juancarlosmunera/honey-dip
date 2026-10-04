"""Aggregate-only pulls from the hive ES for the awareness charts. No raw IPs kept."""
import json, re, subprocess, sys, collections

SENSORS = {"159.203.107.135": "New York (ICS)", "161.35.218.239": "Frankfurt", "143.198.78.249": "San Francisco"}
SELF = "src_ip:(162.225.16.124 OR 149.88.17.* OR 104.248.147.202 OR 159.203.107.135 OR 161.35.218.239 OR 143.198.78.249 OR 10.77.0.*)"
NOT_HONEYPOT = ["P0f", "Suricata", "Fatt", "NGINX", "ssh-rsa"]

def es(body):
    p = subprocess.run(
        ["ssh", "-p", "64295", "-o", "BatchMode=yes", "honey@10.77.0.1",
         "curl -s -H 'Content-Type: application/json' http://127.0.0.1:64298/logstash-*/_search -d @-"],
        input=json.dumps(body), capture_output=True, text=True, timeout=180)
    r = json.loads(p.stdout)
    if "error" in r:
        sys.exit(f"ES error: {json.dumps(r['error'])[:600]}")
    return r

def q(*must, honeypot=True, sensors=True):
    b = {"bool": {"must": list(must), "must_not": [{"query_string": {"query": SELF}}]}}
    if sensors:
        b["bool"]["must"].append({"terms": {"t-pot_ip_ext.keyword": list(SENSORS)}})
    if honeypot:
        b["bool"]["must_not"].append({"terms": {"type.keyword": NOT_HONEYPOT}})
    return b

def buckets(r, name):
    return [(b["key"], b["doc_count"]) for b in r["aggregations"][name]["buckets"]]

out = {}
login = {"terms": {"eventid.keyword": ["cowrie.login.failed", "cowrie.login.success"]}}

r = es({"size": 0, "query": q(), "track_total_hits": True, "aggs": {
    "ips": {"cardinality": {"field": "geoip.ip"}},
    "types": {"terms": {"field": "type.keyword", "size": 25}},
    "countries": {"terms": {"field": "geoip.country_name.keyword", "size": 12}},
    "per_sensor": {"terms": {"field": "t-pot_ip_ext.keyword", "size": 5}},
    "tl": {"date_histogram": {"field": "@timestamp", "fixed_interval": "1h"},
           "aggs": {"t": {"terms": {"field": "type.keyword", "size": 6}}}}}})
a = r["aggregations"]
out["total"] = r["hits"]["total"]["value"]
out["unique_sources"] = a["ips"]["value"]
out["types"] = buckets(r, "types")
out["countries"] = buckets(r, "countries")
out["per_sensor"] = [(SENSORS[k], c) for k, c in buckets(r, "per_sensor")]
out["timeline"] = [(b["key_as_string"], b["doc_count"], {t["key"]: t["doc_count"] for t in b["t"]["buckets"]})
                   for b in a["tl"]["buckets"]]

r = es({"size": 0, "query": q({"term": {"type.keyword": "Cowrie"}}, login), "track_total_hits": True, "aggs": {
    "u": {"terms": {"field": "username.keyword", "size": 15}},
    "p": {"terms": {"field": "password.keyword", "size": 15}},
    "pairs": {"multi_terms": {"terms": [{"field": "username.keyword"}, {"field": "password.keyword"}], "size": 10}},
    "succ": {"filter": {"term": {"eventid.keyword": "cowrie.login.success"}}}}})
out["logins"] = r["hits"]["total"]["value"]
out["login_success"] = r["aggregations"]["succ"]["doc_count"]
out["usernames"] = buckets(r, "u")
out["passwords"] = buckets(r, "p")
out["pairs"] = [(" / ".join(b["key"]), b["doc_count"]) for b in r["aggregations"]["pairs"]["buckets"]]

r = es({"size": 0, "query": q({"term": {"type.keyword": "Cowrie"}}, {"term": {"eventid.keyword": "cowrie.command.input"}}),
        "aggs": {"c": {"terms": {"field": "input.keyword", "size": 40}}}})
out["commands_raw"] = buckets(r, "c")

r = es({"size": 0, "query": q({"term": {"type.keyword": "Suricata"}}, honeypot=False),
        "aggs": {"s": {"terms": {"field": "alert.signature.keyword", "size": 1000}}}})
cves = collections.Counter()
for sig, c in buckets(r, "s"):
    for cve in set(re.findall(r"CVE[-_ ](\d{4})[-_ ](\d{4,7})", sig)):
        cves[f"CVE-{cve[0]}-{cve[1]}"] += c
out["cves"] = cves.most_common(15)

r = es({"size": 0, "query": q({"term": {"type.keyword": "ConPot"}}),
        "aggs": {"p": {"terms": {"field": "data_type.keyword", "size": 10}}}})
out["ics"] = buckets(r, "p")

first = []
for ip, name in SENSORS.items():
    def mn(query):
        rr = es({"size": 0, "query": query, "aggs": {"m": {"min": {"field": "@timestamp"}}}})
        return rr["aggregations"]["m"].get("value_as_string")
    on = mn({"bool": {"must": [{"term": {"t-pot_ip_ext.keyword": ip}}]}})
    hp = mn(q({"term": {"t-pot_ip_ext.keyword": ip}}))
    lg = mn(q({"term": {"t-pot_ip_ext.keyword": ip}}, {"term": {"type.keyword": "Cowrie"}}, login))
    first.append({"sensor": name, "online": on, "first_honeypot_event": hp, "first_login_attempt": lg})
out["first"] = first

json.dump(out, open(sys.argv[1], "w"), indent=1)
print("total", out["total"], "sources", out["unique_sources"], "logins", out["logins"], "success", out["login_success"])
print("cves", out["cves"][:5]); print("ics", out["ics"]); print("first", json.dumps(first, indent=1))
