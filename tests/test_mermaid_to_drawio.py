"""Check editable XML and flowchart semantics through the local CLI."""

from collections import Counter
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / 'bin/mermaid-to-drawio'
REVERSE = SCRIPT.with_name('drawio-to-mermaid')


class MermaidTests(unittest.TestCase):
    def run_cli(self, source, expected=0, file_input=False):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'flow.mmd'
            path.write_text(source, encoding='utf-8')
            result = subprocess.run([str(SCRIPT), str(path) if file_input else '-'],
                                    input=None if file_input else source,
                                    capture_output=True, text=True, timeout=5)
            self.assertEqual(path.read_text(encoding='utf-8'), source)
        self.assertEqual(result.returncode, expected, result.stderr)
        if expected:
            self.assertEqual(result.stdout, '')
            self.assertIn('mermaid-to-drawio:', result.stderr)
            return result.stderr
        self.assertEqual(result.stderr, '')
        root = ET.fromstring(result.stdout)
        self.assertEqual(root.tag, 'mxfile')
        cells = root.findall('./diagram/mxGraphModel/root/mxCell')
        self.assertEqual(len({cell.get('id') for cell in cells}), len(cells))
        for cell in cells[2:]:
            self.assertIsNotNone(cell.find("mxGeometry[@as='geometry']"))
        return cells

    def test_nodes_labels_chains_and_editable_edges(self):
        source = '''```mermaid
flowchart LR
%% A conversation-derived flowchart
Start("開始") --> Decide{Ready?} -->|"yes & #quot;go#quot;"| Work["A #38; B<br/>#60;tag#62; #91;x#93;"]
Decide -.->|no| Start
Work --- End
End <-- Start
Start <--> End
Work ==> End
Start --> Decide
Solo -.- Solo
Solo
```
'''
        cells = self.run_cli(source, file_input=True)
        nodes = {cell.get('id'): cell for cell in cells if cell.get('vertex') == '1'}
        self.assertEqual([cell.get('value') for cell in nodes.values()],
                         ['開始', 'Ready?', 'A & B\n<tag> [x]', 'End', 'Solo'])
        self.assertIn('rounded=1;', nodes['n1'].get('style'))
        self.assertIn('rhombus;', nodes['n2'].get('style'))
        edges = [cell for cell in cells if cell.get('edge') == '1']
        self.assertEqual(Counter((e.get('source'), e.get('target'), e.get('value')) for e in edges), Counter([
            ('n1', 'n2', ''), ('n2', 'n3', 'yes & "go"'), ('n2', 'n1', 'no'),
            ('n3', 'n4', ''), ('n4', 'n1', ''), ('n1', 'n4', ''), ('n3', 'n4', ''), ('n1', 'n2', ''),
            ('n5', 'n5', ''),
        ]))
        self.assertIn('dashed=1;', edges[2].get('style'))
        self.assertIn('endArrow=none;', edges[3].get('style'))
        self.assertIn('startArrow=classic;endArrow=none;', edges[4].get('style'))
        self.assertIn('startArrow=classic;endArrow=classic;', edges[5].get('style'))
        self.assertIn('strokeWidth=3;', edges[6].get('style'))
        self.assertIn('dashed=1;', edges[8].get('style'))
        self.assertIn('endArrow=none;', edges[8].get('style'))
        self.assertTrue(all(e.get('source') in nodes and e.get('target') in nodes for e in edges))

    def test_deterministic_directions_and_forward_definitions(self):
        for direction in ('TB', 'TD', 'BT', 'LR', 'RL'):
            with self.subTest(direction=direction):
                source = f'graph {direction};\nA --> B --> A;\nB["Defined later"]\nA[First]\n'
                cells = self.run_cli(source)
                self.assertEqual([ET.tostring(c) for c in cells],
                                 [ET.tostring(c) for c in self.run_cli(source)])
                a, b = cells[2:4]
                self.assertEqual([a.get('value'), b.get('value')], ['First', 'Defined later'])
                axis = 'x' if direction in ('LR', 'RL') else 'y'
                positions = [int(c.find('mxGeometry').get(axis)) for c in (a, b)]
                self.assertEqual(positions[0] > positions[1], direction in ('BT', 'RL'))

    def test_existing_drawio_fixture_round_trip(self):
        fixture = SCRIPT.parent.parent / 'tests/fixtures/drawio-to-mermaid/flow.drawio'
        result = subprocess.run([str(REVERSE), str(fixture)], capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        cells = self.run_cli(result.stdout)
        nodes = {c.get('id'): c.get('value') for c in cells if c.get('vertex') == '1'}
        self.assertEqual(list(nodes.values()), ['A', 'XXX', 'YY\nYyy-y', 'Zzzz', 'W_w', 'B'])
        edges = [c for c in cells if c.get('edge') == '1']
        self.assertEqual(Counter((nodes[e.get('source')], nodes[e.get('target')], e.get('value')) for e in edges), Counter([
            ('Zzzz', 'W_w', ''), ('W_w', 'YY\nYyy-y', 'Loop'), ('XXX', 'YY\nYyy-y', 'first'),
            ('A', 'XXX', ''), ('YY\nYyy-y', 'Zzzz', 'second'), ('B', 'W_w', 'Abcde'),
        ]))
        self.assertEqual(sum('dashed=1;' in e.get('style') for e in edges), 2)

    def test_unsupported_or_malformed_syntax_fails_without_partial_xml(self):
        statements = [
            'subgraph G', 'A & B --> C', 'A -- yes --> B', 'A --> B:::red',
            'A@{ shape: rect }', 'A((Circle))', 'A -->', 'A --> B; B --> C',
            'A["x"]\nA["y"]', 'style A fill:red', 'A ~~~ B', 'A --x B',
            'A["<b>bold</b>"]', 'A["#unknown;"]', 'A["#0;"]', 'A["bad\x00"]', 'A["bad\ufffe"]',
            'A --> B %% inline comment', '%%{init: {}}%%', '```',
        ]
        for statement in statements:
            with self.subTest(statement=statement):
                error = self.run_cli('flowchart TD\n' + statement, expected=1)
                self.assertIn('line ', error)
        for source in ('', 'sequenceDiagram\nA->>B: hi', 'flowchart XX\nA', 'flowchart LR', '```mermaid\nflowchart LR\nA'):
            with self.subTest(source=source):
                self.run_cli(source, expected=1)

    def test_missing_file(self):
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run([str(SCRIPT), str(Path(directory) / 'missing')], capture_output=True,
                                    text=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, '')
        self.assertIn('mermaid-to-drawio:', result.stderr)


if __name__ == '__main__':
    unittest.main()
