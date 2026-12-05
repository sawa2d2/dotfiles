"""Semantic CLI checks using synthetic documents and an authorized draw.io fixture."""

import base64
from collections import Counter
import hashlib
import re
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zlib
from pathlib import Path
from urllib.parse import quote

SCRIPT = Path(__file__).resolve().parents[1] / "bin/drawio-to-mermaid"


def shape(root, ident, text, x, y, width=20, height=40, parent="1", style=""):
    cell = ET.SubElement(root, "mxCell", id=ident, value=text, vertex="1", parent=parent, style=style)
    ET.SubElement(cell, "mxGeometry", x=str(x), y=str(y), width=str(width), height=str(height))
    return cell


def edge(root, ident, source=None, target=None, point=None, waypoints=(), style="", text="", target_point=None):
    attrs = dict(id=ident, edge="1", parent="1", style=style, value=text)
    if source is not None:
        attrs["source"] = source
    if target is not None:
        attrs["target"] = target
    cell = ET.SubElement(root, "mxCell", attrs)
    geo = ET.SubElement(cell, "mxGeometry", relative="1")
    for name, value in (("sourcePoint", point), ("targetPoint", target_point)):
        if value is not None:
            ET.SubElement(geo, "mxPoint", {"as": name, "x": str(value[0]), "y": str(value[1])})
    if waypoints:
        points = ET.SubElement(geo, "Array", {"as": "points"})
        for x, y in waypoints:
            ET.SubElement(points, "mxPoint", x=str(x), y=str(y))
    return cell


class DrawioTests(unittest.TestCase):
    def setUp(self):
        self.model = ET.Element("mxGraphModel")
        self.root = ET.SubElement(self.model, "root")
        ET.SubElement(self.root, "mxCell", id="0")
        ET.SubElement(self.root, "mxCell", id="1", parent="0")
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.input = Path(self.temp.name) / "sample.drawio"

    def run_cli(self, document=None, expected=0):
        self.input.write_bytes(document if document is not None else ET.tostring(self.model))
        before = hashlib.sha256(self.input.read_bytes()).digest()
        result = subprocess.run([str(SCRIPT), str(self.input)], capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, expected, result.stderr)
        self.assertEqual(hashlib.sha256(self.input.read_bytes()).digest(), before)
        if expected == 0:
            self.assertEqual(result.stderr, "")
            self.assertIn("```mermaid\nflowchart LR\n", result.stdout)
            self.assertRegex(result.stdout, r"(?s)\A(?:```mermaid\n(?:(?!```).)*\n```\n\s*)+\Z")
        else:
            self.assertEqual(result.stdout, "")
            self.assertIn("drawio-to-mermaid:", result.stderr)
        return result.stdout

    def test_repository_fixture_preserves_labels_edges_and_unresolved_endpoint(self):
        fixture = SCRIPT.parent.parent / "tests/fixtures/drawio-to-mermaid/flow.drawio"
        output = self.run_cli(fixture.read_bytes())
        nodes = dict(re.findall(r'^  (n\d+)\["(.*)"\]$', output, re.MULTILINE))
        self.assertEqual(list(nodes.values()), ["A", "XXX", "YY<br/>Yyy-y", "Zzzz", "W_w", "B"])
        edges = Counter(
            (nodes[source], connector, caption, nodes[target])
            for source, connector, caption, target in re.findall(
                r'^  (n\d+) (-->|-\.->)(?:\|"([^"]*)"\|)? (n\d+)$', output, re.MULTILINE
            )
        )
        self.assertEqual(edges, Counter([
            ("Zzzz", "-->", "", "W_w"),
            ("W_w", "-->", "Loop", "YY<br/>Yyy-y"),
            ("XXX", "-->", "first", "YY<br/>Yyy-y"),
            ("A", "-.->", "", "XXX"),
            ("YY<br/>Yyy-y", "-->", "second", "Zzzz"),
            ("B", "-.->", "Abcde", "W_w"),
        ]))
        inferred = output.split("  %% Inferred connections\n")[1].split("\n\n  %%")[0].splitlines()
        self.assertEqual(len(inferred), 2)
        self.assertRegex(inferred[0], r"source -> A .*boundary distance 20")
        self.assertRegex(inferred[1], r"source -> B .*boundary distance 10")
        unresolved = output.split("  %% Unresolved items\n")[1].split("\n\n  %%")[0].splitlines()
        self.assertEqual(len(unresolved), 2)
        self.assertIn("cO8I-ujzN2_5_hkrX2fo-1 target: no shape boundary within 20 units", unresolved[0])
        self.assertIn("edge omitted", unresolved[1])

    def test_definitions_follow_position_within_each_parent(self):
        shape(self.root, "bottom", "Bottom", 0, 200)
        shape(self.root, "right", "Top right", 100, 0)
        shape(self.root, "group", "Group", 0, 100, 200, 80)
        shape(self.root, "child-right", "Child right", 80, 0, parent="group")
        shape(self.root, "child-left", "Child left", 0, 0, parent="group")
        shape(self.root, "first", "Top left first", 0, 0)
        shape(self.root, "second", "Top left second", 0, 0)
        missing = shape(self.root, "missing", "Unknown position", 0, 0)
        missing.remove(missing.find("mxGeometry"))
        output = self.run_cli()
        definitions = re.findall(r'^\s+(?:subgraph )?n\d+\["(.*?)"\]$', output, re.MULTILINE)
        self.assertEqual(definitions, [
            "Top left first", "Top left second", "Top right", "Group",
            "Child left", "Child right", "Bottom", "Unknown position",
        ])
        self.assertNotIn("~~~", output)
        self.assertEqual(output.count("subgraph "), 1)

    def test_explicit_duplicates_and_realistic_unattached_actor(self):
        shape(self.root, "poc", "PoC", 510, 360, 120)
        shape(self.root, "decision", "Decision", 670, 360, 120)
        shape(self.root, "actor", "<span>Decision</span><div>Maker</div>", 750, 460, style="html=1;")
        edge(self.root, "first", "poc", "decision")
        edge(self.root, "duplicate", "poc", "decision", point=(760, 450))
        edge(self.root, "loose", target="decision", point=(760, 450), style="dashed=1;edgeStyle=orthogonalEdgeStyle;")
        output = self.run_cli()
        self.assertEqual(output.count("n1 --> n2"), 2)
        self.assertIn('n3["Decision<br/>Maker"]', output)
        self.assertIn("n3 -.-> n2", output)
        self.assertIn("loose source -> Decision\n  %% Maker (actor)", output)
        self.assertIn("boundary distance 10", output)
        self.assertIn("  %% Unresolved items\n  %% None.", output)
        self.assertNotIn("duplicate source", output)

    def test_html_labels_edge_labels_and_syntax_escaping(self):
        shape(self.root, "a", '<div>A &amp; B</div><div>"雪" | [x] #35; ```</div>', 0, 0, style="html=1;")
        shape(self.root, "b", "literal <tag>", 100, 0)
        edge(self.root, "e", "a", "b", text='say "yes" | no', style="startArrow=classic;endArrow=none;")
        child = ET.SubElement(self.root, "mxCell", id="caption", parent="e", vertex="1", value="detail")
        ET.SubElement(child, "mxGeometry", relative="1")
        output = self.run_cli()
        self.assertIn('A #38; B<br/>#34;雪#34; #124; #91;x#93; #35;35; #96;#96;#96;', output)
        self.assertIn('literal #60;tag#62;', output)
        self.assertIn('n1 <--|"say #34;yes#34; #124; no<br/>detail"| n2', output)
        self.assertEqual(output.count("```"), 2)
        self.assertNotIn("n3[", output)

    def test_ambiguous_and_unmatched_endpoints_are_disclosed(self):
        shape(self.root, "left", "Left", 0, 0)
        shape(self.root, "right", "Right", 40, 0)
        edge(self.root, "ambiguous", target="right", point=(30, 20), style="edgeStyle=orthogonalEdgeStyle;", text="uncertain")
        edge(self.root, "far", target="right", point=(900, 900))
        edge(self.root, "missing", target="right")
        edge(self.root, "bad-reference", "deleted", "right", point=(20, 20))
        output = self.run_cli()
        self.assertIn("ambiguous nearby shapes: left, right", output)
        self.assertIn("label: uncertain", output)
        self.assertIn("no shape boundary within 20 units", output)
        self.assertIn("no explicit endpoint or endpoint coordinates", output)
        self.assertIn("unknown explicit endpoint deleted", output)
        self.assertNotIn(" --> ", output)
        self.assertIn("  %% Inferred connections\n  %% None.", output)

    def test_local_waypoint_direction_breaks_boundary_tie(self):
        shape(self.root, "left", "Left", 0, 0)
        shape(self.root, "right", "Right", 40, 0)
        shape(self.root, "end", "End", 100, 100)
        edge(self.root, "e", target="end", point=(30, 20), waypoints=[(60, 20)], style="edgeStyle=orthogonalEdgeStyle;")
        output = self.run_cli()
        self.assertIn("n1 --> n3", output)
        self.assertIn("resolved by local line direction", output)

    def test_target_inference_and_straight_line_direction(self):
        shape(self.root, "left", "Left", 0, 0)
        shape(self.root, "right", "Right", 40, 0)
        shape(self.root, "source", "Source", 100, 0)
        edge(self.root, "e", source="source", target_point=(30, 20))
        output = self.run_cli()
        self.assertIn("n3 --> n1", output)
        self.assertIn("e target", output)

    def test_containment_offsets_metadata_and_notes(self):
        group = shape(self.root, "group", "Boundary", 200, 300, 200, 200)
        shape(self.root, "child", "Service", 10, 20, parent="group")
        shape(self.root, "outside", "Client", 500, 300)
        edge(self.root, "loose", target="outside", point=(220, 310))
        wrapper = ET.SubElement(self.root, "object", id="note", label="Remember backups", description="Daily & weekly")
        shape(wrapper, "ignored", "", 600, 500, style="shape=note;")
        output = self.run_cli()
        self.assertIn('subgraph n1["Boundary"]\n    n2["Service"]\n  end', output)
        self.assertIn("n2 --> n3", output)
        self.assertIn("note description: Daily & weekly", output)
        self.assertIn("Remember backups", output)

    def test_compressed_and_uncompressed_pages(self):
        shape(self.root, "a", "Service", 0, 0)
        raw = ET.tostring(self.model)
        compressor = zlib.compressobj(wbits=-15)
        encoded = base64.b64encode(compressor.compress(quote(raw.decode(), safe="").encode()) + compressor.flush()).decode()
        doc = ET.Element("mxfile")
        ET.SubElement(doc, "diagram", name="Compressed").text = encoded
        ET.SubElement(doc, "diagram", name="Plain").append(self.model)
        output = self.run_cli(ET.tostring(doc))
        self.assertEqual(output.count('n1["Service"]'), 2)
        self.assertIn("%% Page: Compressed", output)
        self.assertIn("%% Page: Plain", output)

    def test_notes_are_comments_inside_fenced_mermaid(self):
        wrapper = ET.SubElement(self.root, "object", id="note", label="Note",
                                description="First line\nn1 --> n2\n```\n%%{init: {}}%%")
        shape(wrapper, "ignored", "", 0, 0)
        output = self.run_cli()
        self.assertIn("  %% Inferred connections\n  %% None.", output)
        self.assertIn("  %% Unresolved items\n  %% None.", output)
        self.assertIn("  %% Design notes\n  %% - note description: First line", output)
        self.assertIn("\n  %% n1 --> n2\n  %% #96;#96;#96;\n  %% %%{init: {}}%%", output)
        self.assertEqual(output.count("```"), 2)
        self.assertTrue(output.endswith("\n```\n"))

    def test_operational_errors_have_no_markdown(self):
        for document in (b"not XML", b"<mxfile/>", b"<mxfile><diagram>bad!</diagram></mxfile>", b"<other/>"):
            with self.subTest(document=document):
                self.run_cli(document, expected=1)
        result = subprocess.run([str(SCRIPT), str(self.input) + ".missing"], capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertIn("drawio-to-mermaid:", result.stderr)


if __name__ == "__main__":
    unittest.main()
