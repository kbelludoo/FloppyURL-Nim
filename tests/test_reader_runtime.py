"""Offline reader tests via the actual Nim CLI; no network or JS execution."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

BIN = str(Path(sys.argv.pop(1)).resolve())
BASE = "https://example.invalid/guide/index.html"
CODE = 'if true:\n    echo "two  spaces"\n    echo "done"'
FIXTURE = f"""<!doctype html><html><head><title>Test &amp; Page</title>
<style>p {{ display:none }}</style></head><body>
<h1>Technical test – ação</h1><p>Cost R$ 19,90; exact value 0.0025.</p>
<form><label>Required parameter</label><button>Confirm test</button>
<input value="SECRET_FIXTURE"><textarea>SECRET_TEXTAREA</textarea></form>
<table><tr><th>Measure</th><th colspan="2">Value</th></tr>
<tr><td>latency</td><td>17 ms</td><td>p99</td></tr></table>
<pre>{CODE}</pre><a HREF="../manual?q=a&amp;b=2">Manual</a>
<a href="https://example.invalid/guide/other">Other</a>
<img alt="Diagram legend" src="fixture.png">
<div hidden>HIDDEN_FIXTURE</div>
<script>if (a < b) {{ console.log("SCRIPT_FIXTURE") }}</script>
</body></html>"""


def invoke(data=None, args=("--read",), raw=None):
    if raw is None:
        raw = json.dumps(data, ensure_ascii=False)
    with tempfile.TemporaryDirectory(prefix="reader-test-") as tmp:
        env = {"PATH": os.environ.get("PATH", ""), "HOME": tmp,
               "USERPROFILE": tmp, "NO_PROXY": "*"}
        if os.name == "nt":
            env["SystemRoot"] = os.environ["SystemRoot"]
        p = subprocess.run([BIN, *args], input=raw.encode(), cwd=tmp, env=env,
                           capture_output=True, timeout=10)
        return p.returncode, json.loads(p.stdout), p.stderr


def request(body=FIXTURE, **kw):
    return dict(url=BASE, http_status=200, content_type="text/html; charset=utf-8",
                body=body) | kw


class ReaderTests(unittest.TestCase):
    def test_fidelity_and_provenance(self):
        c, data, _ = invoke(request())
        self.assertEqual(c, 0)
        self.assertTrue(data["ok"])
        self.assertFalse(data["fetch_performed"])
        self.assertEqual(data["source_url"], BASE)
        self.assertEqual(data["http_status"], 200)
        self.assertEqual(data["source_sha256"], hashlib.sha256(FIXTURE.encode()).hexdigest())
        self.assertEqual(data["title"], "Test & Page")
        self.assertEqual(data["parser_error_count"], 0)
        self.assertFalse(data["preprocess_incomplete"])
        for fact in ["ação", "19,90", "0.0025", "17 ms", "Required parameter",
                     "Confirm test", "Diagram legend"]:
            self.assertIn(fact, data["text"])
        self.assertEqual(data["pre_blocks"], [CODE])
        self.assertIn(CODE, data["text"])
        self.assertEqual(data["links"][0], {"url": "https://example.invalid/manual?q=a&b=2",
                                            "label": "Manual"})
        self.assertEqual(data["tables"][0][0][1]["colspan"], "2")
        self.assertEqual(data["tables"][0][1][1]["text"], "17 ms")
        for excluded in ["SECRET_FIXTURE", "SECRET_TEXTAREA", "HIDDEN_FIXTURE", "SCRIPT_FIXTURE"]:
            self.assertNotIn(excluded, json.dumps(data))
        self.assertEqual(data["omitted_input_controls"], 2)

    def test_source_error_does_not_become_content(self):
        for code in [301, 401, 403, 404, 500]:
            rc, data, _ = invoke(request("PRIVATE_ERROR_BODY", http_status=code))
            self.assertNotEqual(rc, 0)
            self.assertFalse(data["ok"])
            self.assertEqual(data["http_status"], code)
            self.assertNotIn("PRIVATE_ERROR_BODY", json.dumps(data))

    def test_plain_snapshot_no_fabricated_http_status(self):
        plain = "linha  um\n    linha dois\n"
        rc, data, _ = invoke(request(plain, content_type="text/plain", http_status=None))
        self.assertEqual(rc, 0)
        self.assertIsNone(data["http_status"])
        self.assertEqual(data["text"], plain)
        self.assertFalse(data["fetch_performed"])

    def test_link_allowlist_and_base(self):
        h = """<html><head><base href="/docs/"></head><body>
        <a href="manual">good</a><a href="javascript:alert(1)">bad</a>
        <a href="file:///tmp/example">local</a><a href="http://127.0.0.1/">private</a>
        <a href="https://u:p@example.invalid/">credentials</a></body></html>"""
        c, data, _ = invoke(request(h))
        self.assertEqual(c, 0)
        self.assertEqual(data["link_base"], "https://example.invalid/docs/")
        self.assertEqual(data["links"], [{"url":"https://example.invalid/docs/manual","label":"good"}])
        self.assertNotEqual(invoke(request(url="http://localhost/"))[0], 0)

    def test_no_script_and_incomplete_reported(self):
        rc, data, _ = invoke(request("<p>Visible</p><script>not closed"))
        self.assertEqual(rc, 0)
        self.assertTrue(data["preprocess_incomplete"])
        self.assertIn("Visible", data["text"])
        self.assertNotIn("not closed", data["text"])

    def test_json_preserves_numeric_lexemes_and_links(self):
        raw = '{"value":9007199254740993,"ratio":0.000000001,"url":"https://example.invalid/docs","template":"https://example.invalid/{id}"}'
        rc, data, _ = invoke(request(raw, content_type="application/json"))
        self.assertEqual(rc, 0)
        self.assertEqual(data["format"], "json")
        self.assertEqual(data["text"], raw)
        self.assertEqual(data["links"], [{"url":"https://example.invalid/docs","label":""}])
        self.assertNotEqual(invoke(request("{invalid",content_type="application/json"))[0],0)

    def test_csv_preserves_quoted_multiline_records(self):
        raw = 'name,value,url\n"one, two","line1\nline2",https://example.invalid/test\n'
        rc, data, _ = invoke(request(raw, content_type="text/csv"))
        self.assertEqual(rc, 0)
        self.assertEqual(data["format"], "csv")
        self.assertEqual(data["text"], raw)
        self.assertEqual(data["format_metadata"]["rows"], 2)
        self.assertEqual(data["format_metadata"]["first_row_columns"], 3)
        self.assertTrue(data["format_metadata"]["consistent_columns"])
        self.assertEqual(data["links"][0]["url"], "https://example.invalid/test")

    def test_xml_and_rss_without_entities(self):
        raw = '<rss><channel><item><title>ação</title><link>https://example.invalid/news?a=1&amp;b=2</link></item></channel></rss>'
        rc, data, _ = invoke(request(raw, content_type="application/rss+xml"))
        self.assertEqual(rc, 0)
        self.assertEqual(data["format"], "xml")
        self.assertEqual(data["text"], raw)
        self.assertEqual(data["format_metadata"]["feed_items"], 1)
        self.assertEqual(data["links"][0]["url"], "https://example.invalid/news?a=1&b=2")
        for bad in ['<root><broken></root>', '<!DOCTYPE root [<!ENTITY x SYSTEM "https://example.invalid/entity">]><root>&x;</root>']:
            self.assertNotEqual(invoke(request(bad, content_type="application/xml"))[0],0)

    def test_markdown_and_text_public_link_candidates(self):
        raw = '[manual](../manual)\nhttps://example.invalid/news.\n    preserve indent\n'
        rc, data, _ = invoke(request(raw, content_type="text/markdown"))
        self.assertEqual(rc, 0)
        self.assertEqual(data["text"], raw)
        self.assertEqual({x["url"] for x in data["links"]},
                         {"https://example.invalid/manual","https://example.invalid/news"})

    def test_links_inside_pre_preserve_text(self):
        raw = '<pre>  Section <a href="#s">3</a>\nNext line</pre>'
        rc, data, _ = invoke(request(raw))
        self.assertEqual(rc, 0)
        self.assertEqual(data["pre_blocks"], ["  Section 3\nNext line"])
        self.assertEqual(data["links"], [{"url":BASE+"#s","label":"3"}])

    def test_binary_dispatch_and_extracted_text_provenance(self):
        for mime, handler in [("application/pdf","document_extractor"),("image/png","image_viewer"),("video/mp4","media_viewer"),("audio/wav","media_viewer")]:
            rc, data, _ = invoke(request("",content_type=mime))
            self.assertNotEqual(rc, 0)
            self.assertEqual(data["requires_handler"], handler)
        rc, data, _ = invoke(request("Extracted page",content_type="text/plain",original_content_type="application/pdf"))
        self.assertEqual(rc, 0)
        self.assertEqual(data["original_content_type"], "application/pdf")
        self.assertEqual(data["source_sha256"],hashlib.sha256(b"Extracted page").hexdigest())
        self.assertEqual(data["text"],"Extracted page")

    def test_navigation_view_omits_large_feed_body(self):
        raw = '<rss><channel><item><title>Topic</title><link>https://example.invalid/item</link><pubDate>2027</pubDate><description>' + 'x'*10000 + '</description></item></channel></rss>'
        rc, data, _ = invoke(request(raw, content_type="application/rss+xml",view="navigation"))
        self.assertEqual(rc, 0)
        self.assertEqual(data["text"], "")
        self.assertTrue(data["text_truncated"])
        self.assertEqual(data["format_metadata"]["feed_index"],
                         [{"title":"Topic","url":"https://example.invalid/item","date":"2027"}])
        self.assertEqual(data["source_sha256"],hashlib.sha256(raw.encode()).hexdigest())
        rc, data, _ = invoke(request("é"*4095+"abc"+"é",content_type="text/plain",view="navigation"))
        self.assertEqual(rc,0)
        self.assertLessEqual(len(data["text"].encode()),8192)
        self.assertTrue(data["text_truncated"])
        self.assertEqual(data["view"],"navigation")
        self.assertNotEqual(invoke(request(view="unknown"))[0],0)

    def test_answer_evidence_offsets_and_no_invention(self):
        raw = """<html><body><p>Overview and unrelated news.</p>
        <p>Taxa de latência p99: 17 ms. Capacidade de memória: 8 GB.</p>
        <p>Other data about navigation.</p>
        <a href="/benchmarks">Benchmarks de latência p99</a>
        <a href="/news">News</a></body></html>"""
        rc, full, _ = invoke(request(raw))
        self.assertEqual(rc, 0)
        rc, data, _ = invoke(request(raw,view="answer",query="Qual a latencia p99?"))
        self.assertEqual(rc,0)
        self.assertTrue(data["evidence_found"])
        self.assertFalse(data["answer_generated"])
        self.assertIn("17 ms",data["evidence"][0]["text"])
        self.assertEqual(data["next_paths"][0]["path"],"/benchmarks")
        extracted=full["text"].encode()
        self.assertEqual(data["extracted_text_sha256"],hashlib.sha256(extracted).hexdigest())
        for evidence in data["evidence"]:
            self.assertEqual(extracted[evidence["start_byte"]:evidence["end_byte"]].decode(),evidence["text"])
        rc, d, _ = invoke(request(raw,view="answer",query="quantum teleportation"))
        self.assertEqual(rc,0)
        self.assertFalse(d["evidence_found"])
        self.assertEqual(d["evidence"],[])
        self.assertNotEqual(invoke(request(raw,view="answer",query="a e o"))[0],0)

    def test_public_paths_not_script_execution_or_form_submission(self):
        raw = """<html><head><link rel="alternate" href="/feed.xml">
        <link rel="canonical" href="/guide"><script src="/app.js">fetch("/hidden")</script>
        </head><body><a href="/manual">Manual</a><form method="POST" action="/submit">
        <input value="SECRET_SYNTHETIC"></form><img src="/logo.png" alt="Logo">
        <iframe src="/frame"></iframe><script>var privatePath="/hidden2";</script>
        <script src="http://localhost/private">x</script></body></html>"""
        rc, data, _ = invoke(request(raw,view="navigation"))
        self.assertEqual(rc,0)
        paths={x["path"]:x for x in data["declared_paths"]}
        self.assertEqual(paths["/app.js"]["kind"],"script_resource")
        self.assertEqual(paths["/feed.xml"]["kind"],"document_relation")
        self.assertEqual(paths["/submit"]["method"],"POST")
        self.assertEqual(paths["/frame"]["kind"],"frame_resource")
        self.assertTrue(all(not x["follow_automatically"] for x in paths.values()))
        self.assertNotIn("/hidden",json.dumps(data))
        self.assertNotIn("SECRET_SYNTHETIC",json.dumps(data))
        self.assertNotIn("/private",paths)
        rc, answer, _ = invoke(request(raw,view="answer",query="feed manual"))
        self.assertEqual(rc,0)
        self.assertIn("/feed.xml",{x["path"] for x in answer["next_paths"]})
        self.assertNotIn("/submit",{x["path"] for x in answer["next_paths"]})
        self.assertNotIn("/app.js",{x["path"] for x in answer["next_paths"]})
        rc, paths, _ = invoke(request(raw,view="answer",query="javascript script"))
        self.assertEqual(rc,0)
        self.assertFalse(paths["evidence_found"])
        self.assertIn("/app.js",{x["path"] for x in paths["resource_paths"]})
        self.assertNotIn("hidden2",json.dumps(paths))

    def test_exact_versions_and_absent_version(self):
        raw = """<p>Nim 2.4.2: latência p99 de 247,0 ms.</p>
        <a href="/v2.4.2">Nim 2.4.2 benchmark</a>
        <p>Nim 2.4.4: latência p99 de 0,247 ms.</p>
        <a href="/v2.4.4">Nim 2.4.4 benchmark</a>
        <p>Nim 2.4.4 não atingiu 247,0 ms no cenário de controle.</p>"""
        for version, value in [("2.4.2", "247,0 ms"), ("2.4.4", "0,247 ms")]:
            rc, d, _ = invoke(request(raw,view="answer",query="Qual a latência p99 no Nim "+version+"?"))
            self.assertEqual(rc,0)
            self.assertEqual(d["query_literals"], [version])
            self.assertEqual(d["exact_status"], "matched_in_evidence")
            self.assertIn("Nim "+version+": latência p99 de "+value,d["evidence"][0]["text"])
            self.assertEqual(d["next_paths"][0]["path"],"/v"+version)
            self.assertTrue(d["next_paths"][0]["literal_match"])
        rc, d, _ = invoke(request(raw,view="answer",query="Nim 2.4.8 latency"))
        self.assertEqual(rc,0)
        self.assertEqual(d["exact_status"],"missing_literal")
        self.assertEqual(d["missing_literals"],["2.4.8"])
        self.assertFalse(d["evidence_found"])
        self.assertEqual(d["evidence"],[])
        rc,d,_=invoke(request("<p>Nim 2.4.40 and 2.4.4-beta</p><p>Nim 12.4.4</p>",view="answer",query="Nim 2.4.4"))
        self.assertEqual(rc,0)
        self.assertFalse(d["evidence_found"])

    def test_numeric_units_negation_and_coincidence(self):
        raw = """<p>Nim 2.4.2: latência p99 de 247,0 ms.</p>
        <p>Nim 2.4.4: latência p99 de 0,247 ms.</p>
        <p>Nim 2.4.4 não atingiu 247,0 ms no cenário de controle.</p>"""
        for value,expected in [("0,247 ms","Nim 2.4.4: latência"),("247,0 ms","Nim 2.4.2: latência")]:
            rc,d,_=invoke(request(raw,view="answer",query="latência p99 "+value))
            self.assertEqual(rc,0)
            self.assertEqual(d["query_literals"],[value])
            self.assertIn(expected,d["evidence"][0]["text"])
            self.assertFalse(d["answer_generated"])
        rc,d,_=invoke(request(raw,view="answer",query="latência p99 0,247 s"))
        self.assertEqual(rc,0)
        self.assertFalse(d["evidence_found"])
        self.assertEqual(d["missing_literals"],["0,247 s"])
        rc,d,_=invoke(request(raw,view="answer",query="Nim 2.4.2 0,247 ms"))
        self.assertEqual(rc,0)
        self.assertEqual(d["exact_status"],"not_coincident")
        self.assertFalse(d["evidence_found"])
        rc,d,_=invoke(request(raw,view="answer",query="Nim 2.4.4 atingiu 247,0 ms?"))
        self.assertEqual(rc,0)
        self.assertIn("não atingiu 247,0 ms",d["evidence"][0]["text"])
        self.assertFalse(d["answer_generated"])

    def test_signed_and_case_sensitive_units(self):
        raw="<p>Delta -0,247ms.</p><p>Volume 10 Mb.</p>"
        for q in ["Delta 0,247 ms","Volume 10 MB","Delta -0.247 ms"]:
            rc,d,_=invoke(request(raw,view="answer",query=q))
            self.assertEqual(rc,0)
            self.assertFalse(d["evidence_found"])
        rc,d,_=invoke(request(raw,view="answer",query="Delta -0,247 ms"))
        self.assertEqual(rc,0)
        self.assertTrue(d["evidence_found"])
        self.assertIn("-0,247ms",d["evidence"][0]["text"])
        rc,d,_=invoke(request("<p>Memória 10 GB.</p>",view="answer",query="10GB"))
        self.assertEqual(rc,0)
        self.assertTrue(d["evidence_found"])
        self.assertEqual(d["query_literals"],["10 GB"])

    def test_csv_version_and_decimal_cells(self):
        # A comma after a dotted number is the CSV delimiter, not part
        # of the literal: version and decimal cells stay exact.
        csv_raw = "versao,latencia_ms,memoria_mb\n2.4.2,247.0,18.5\n2.4.4,0.247,12.8\n"
        rc, d, _ = invoke(request(csv_raw, content_type="text/csv",
                                  view="answer", query="2.4.4 memoria_mb"))
        self.assertEqual(rc, 0)
        self.assertTrue(d["evidence_found"])
        self.assertEqual(d["exact_status"], "matched_in_evidence")
        self.assertIn("2.4.4,0.247,12.8", d["evidence"][0]["text"])
        for q in ["0.247", "12.8"]:
            rc, d, _ = invoke(request(csv_raw, content_type="text/csv",
                                      view="answer", query=q))
            self.assertEqual(rc, 0)
            self.assertTrue(d["evidence_found"], q)
        # Decimal comma and thousands separator keep working.
        raw = "<p>Latência 247,0 ms e preço 1.299,90.</p>"
        for q in ["latência 247,0 ms", "preço 1.299,90"]:
            rc, d, _ = invoke(request(raw, view="answer", query=q))
            self.assertEqual(rc, 0)
            self.assertTrue(d["evidence_found"], q)
        # A version absent from the CSV is still refused.
        rc, d, _ = invoke(request(csv_raw, content_type="text/csv",
                                  view="answer", query="2.4.8 memoria_mb"))
        self.assertEqual(rc, 0)
        self.assertFalse(d["evidence_found"])

    def test_csv_integer_delimiters_are_not_decimal_literals(self):
        raw = "cores,ram_mb\n12,8\n"
        mime = "text/csv; header=present"
        for query in ("12", "8"):
            rc, d, _ = invoke(request(raw, content_type=mime, view="answer", query=query))
            self.assertEqual(rc, 0)
            self.assertTrue(d["evidence_found"])
            self.assertEqual(d["exact_status"], "matched_in_evidence")
            ev = d["evidence"][0]
            self.assertEqual(ev["record_index"], 2)
            self.assertEqual(ev["column_names"], ["cores", "ram_mb"])
            self.assertEqual(ev["text"], "12,8")
            self.assertNotIn("start_byte", ev)
            self.assertIn("canonical CSV", d["offsets"])
        rc, d, _ = invoke(request(raw, content_type=mime, view="answer", query="12,8"))
        self.assertEqual(rc, 0)
        self.assertEqual(d["exact_status"], "missing_literal")
        self.assertFalse(d["evidence_found"])

    def test_csv_decimal_adjacent_integer(self):
        raw = "lat_ms,cores\n0.247,12\n"
        for q in ("0.247", "12", "0.247 12"):
            rc, d, _ = invoke(request(raw, content_type="text/csv", view="answer", query=q))
            self.assertEqual(rc, 0)
            self.assertEqual(d["exact_status"], "matched_in_evidence")
            self.assertEqual(d["evidence"][0]["text"], "0.247,12")
        rc, d, _ = invoke(request(raw, content_type="text/csv", view="answer", query="0.247,12"))
        self.assertEqual(rc, 0)
        self.assertEqual(d["exact_status"], "missing_literal")

    def test_csv_quoted_decimal_and_multiline_record(self):
        import csv
        import io
        raw = 'cores,ram_mb,note\r\n12,"12,8","linha um\r\nlinha ""dois"""\r\n3,9,outro\r\n'
        mime = "text/csv; header=present"
        rc, d, _ = invoke(request(raw, content_type=mime, view="answer", query="12,8 linha dois"))
        self.assertEqual(rc, 0)
        self.assertEqual(d["exact_status"], "matched_in_evidence")
        ev = d["evidence"][0]
        self.assertEqual(ev["record_index"], 2)
        oracle = list(csv.reader(io.StringIO(raw, newline="")))[1]
        actual = next(csv.reader(io.StringIO(ev["text"], newline="")))
        # Nim parsecsv normalizes embedded CRLF to LF; content remains decoded.
        self.assertEqual([x.replace("\r\n", "\n") for x in actual],
                         [x.replace("\r\n", "\n") for x in oracle])
        self.assertEqual(ev["column_names"], ["cores", "ram_mb", "note"])
        self.assertEqual(invoke(request(raw, content_type=mime))[1]["text"], raw)
        self.assertEqual(d["source_sha256"], hashlib.sha256(raw.encode()).hexdigest())
        self.assertEqual(d["extracted_text_sha256"], d["source_sha256"])

    def test_csv_exact_constraints_do_not_cross_records_or_header(self):
        raw = "cores,ram_mb,2027\n12,8,x\n10,9,y\n"
        mime = "text/csv; header=present"
        for q, status in [("12 9", "not_coincident"), ("2027 12", "missing_literal")]:
            rc, d, _ = invoke(request(raw, content_type=mime, view="answer", query=q))
            self.assertEqual(rc, 0)
            self.assertEqual(d["exact_status"], status)
            self.assertFalse(d["evidence_found"])

    def test_csv_unit_is_not_borrowed_from_another_field(self):
        raw = 'value,unit\n12,ms\n"12 ms",x\n'
        rc, d, _ = invoke(request(raw, content_type="text/csv; header=present",
                                  view="answer", query="12 ms"))
        self.assertEqual(rc, 0)
        self.assertTrue(d["evidence_found"])
        self.assertEqual([e["record_index"] for e in d["evidence"]], [3])
        rc, d, _ = invoke(request("value,unit\n12,ms\n",
                                  content_type="text/csv; header=present",
                                  view="answer", query="12 ms"))
        self.assertEqual(rc, 0)
        self.assertEqual(d["exact_status"], "missing_literal")

    def test_csv_oversize_record_abstains_and_does_not_fake_offsets(self):
        raw = "cores,note\n12," + "a" * 950 + "\n"
        rc, d, _ = invoke(request(raw, content_type="text/csv; header=present",
                                  view="answer", query="12"))
        self.assertEqual(rc, 0)
        self.assertEqual(d["exact_status"], "not_coincident")
        self.assertFalse(d["evidence_found"])
        self.assertEqual(d["csv_oversize_records"], 1)

    def test_limits_and_malformed(self):
        for req in [request("x"*(1024*1024+1)), request(content_type="application/octet-stream"),
                    request(http_status="200"), {"url":BASE}]:
            rc, d, _ = invoke(req)
            self.assertNotEqual(rc, 0)
            self.assertFalse(d["ok"])
        rc, d, _ = invoke(raw="{broken")
        self.assertNotEqual(rc, 0)
        self.assertFalse(d["ok"])
        rc, d, _ = invoke(request(), args=("--read","--serve"))
        self.assertNotEqual(rc, 0)
        self.assertFalse(d["ok"])

if __name__ == "__main__":
    unittest.main()
