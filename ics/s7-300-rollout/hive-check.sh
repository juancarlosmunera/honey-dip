q() { docker exec -i elasticsearch curl -s -H Content-Type:application/json "localhost:9200/logstash-*/_search" -d @-; }
echo "== sample doc fields from sensor01"
printf '%s' '{"size":1,"sort":[{"@timestamp":"desc"}],"query":{"query_string":{"query":"honey-sensor01"}},"_source":["@timestamp","type","t-pot_hostname","host","t-pot_ip_ext"]}' | q | python3 -c 'import sys,json; r=json.load(sys.stdin); print(r.get("error",{}).get("root_cause") or [h["_source"] for h in r["hits"]["hits"]])'
echo "== events from sensor01 in the last 5 min"
printf '%s' '{"size":0,"query":{"bool":{"filter":[{"query_string":{"query":"\"honey-sensor01\""}},{"range":{"@timestamp":{"gte":"now-5m"}}}]}},"aggs":{"t":{"terms":{"field":"type.keyword"}},"last":{"max":{"field":"@timestamp"}}}}' | q | python3 -c '
import sys,json; r=json.load(sys.stdin)
if "error" in r: print(r["error"].get("root_cause")); sys.exit()
print("total", r["hits"]["total"]["value"], "newest", r["aggregations"]["last"].get("value_as_string"))
for b in r["aggregations"]["t"]["buckets"]: print("  ", b["key"], b["doc_count"])'
echo "== S7-300 events indexed"
printf '%s' '{"size":0,"query":{"query_string":{"query":"conpot_s7300 OR \"S7comm\" OR \"6ES7\""}}}' | q | python3 -c 'import sys,json; r=json.load(sys.stdin); print(r.get("error",{}).get("root_cause") or r["hits"]["total"]["value"])'
