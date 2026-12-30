# Known-answer tests for pyfastx (input -> asserted value), run by mayhem/test.sh next to upstream's tests.
import os
import tempfile
import unittest

import pyfastx

FA = b">a desc one\nACGTACGTNNACGTAC\nGGTTAA\n>b\nTTGACCA\nACGT\n"
FQ = b"@r1 x\nACGTAC\n+\nIIIIII\n@r2\nGGTT\n+\nHHHH\n"


class Known(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.fa = os.path.join(self.d, "t.fa")
        self.fq = os.path.join(self.d, "t.fq")
        open(self.fa, "wb").write(FA)
        open(self.fq, "wb").write(FQ)

    def test_fasta_basic(self):
        fa = pyfastx.Fasta(self.fa)
        self.assertEqual(len(fa), 2)
        self.assertEqual(fa.size, 33)
        self.assertEqual(fa["a"].seq, "ACGTACGTNNACGTACGGTTAA")
        self.assertEqual(fa["b"].seq, "TTGACCAACGT")
        self.assertEqual(fa["a"].description, "a desc one")
        self.assertEqual(fa[1].name, "b")
        self.assertEqual(fa["a"][2:6].seq, "GTAC")
        self.assertEqual(fa["a"].antisense, "TTAACCGTACGTNNACGTACGT")
        self.assertEqual(fa["b"].reverse, "TGCAACCAGTT")
        self.assertEqual(fa["a"].search("GGTT"), 17)
        self.assertEqual(fa.fetch("b", (3, 6)), "GACC")

    def test_fasta_stats(self):
        fa = pyfastx.Fasta(self.fa)
        self.assertEqual(fa.longest.name, "a")
        self.assertEqual(fa.shortest.name, "b")
        self.assertEqual(fa["b"].composition["A"], 3)
        self.assertEqual(fa["b"].composition["C"], 3)

    def test_fastq_basic(self):
        fq = pyfastx.Fastq(self.fq)
        self.assertEqual(len(fq), 2)
        self.assertEqual(fq[0].seq, "ACGTAC")
        self.assertEqual(fq[0].qual, "IIIIII")
        self.assertEqual(fq["r2"].seq, "GGTT")
        self.assertEqual(fq["r2"].qual, "HHHH")
        self.assertEqual(fq[0].description, "@r1 x")
        self.assertEqual(fq[1].quali, [39, 39, 39, 39])

    def test_fastx(self):
        recs = [(n, s) for n, s in pyfastx.Fastx(self.fa)]
        self.assertEqual(recs, [("a", "ACGTACGTNNACGTACGGTTAA"), ("b", "TTGACCAACGT")])
        recs = [(n, s, q) for n, s, q in pyfastx.Fastx(self.fq)]
        self.assertEqual(recs[1], ("r2", "GGTT", "HHHH"))


if __name__ == "__main__":
    unittest.main()
