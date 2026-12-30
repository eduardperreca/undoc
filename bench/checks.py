"""What a reader sees on the pages. Written from images of the pages, before any
converter was run on them.

row      the cells are in one row of a table, in this order, each in a cell of its own
heading  the text is a heading
order    the phrases come in this order
text     the phrase is there, with words split at the end of a line put back together
item     the phrase starts a line of its own, after a list marker or not

Run it to download the files: python checks.py FILES
"""

import hashlib, pathlib, sys, urllib.request

A = "https://arxiv.org/pdf/"
FILES = {
    # Used while undoc was being written.
    "attention": (A + "1706.03762v7", "seen"),
    "bert": (A + "1810.04805v2", "seen"),
    "lora": (A + "2106.09685v2", "seen"),
    # Never used before these checks.
    "adam": (A + "1412.6980v9", "new"),
    "yolo": (A + "1506.02640v5", "new"),
    "bitcoin": ("https://bitcoin.org/bitcoin.pdf", "new"),
    "apple-fy24q4": ("https://www.apple.com/newsroom/pdfs/fy2024-q4/FY24_Q4_Consolidated_Financial_Statements.pdf", "new"),
    "fomc-projections": ("https://www.federalreserve.gov/monetarypolicy/files/fomcprojtabl20231213.pdf", "new"),
    "fomc-statement": ("https://www.federalreserve.gov/monetarypolicy/files/monetary20240131a1.pdf", "new"),
    "ne555": ("https://www.ti.com/lit/ds/symlink/ne555.pdf", "new"),
    "w4": ("https://www.irs.gov/pub/irs-prior/fw4--2024.pdf", "new"),
    "loper": ("https://www.supremecourt.gov/opinions/23pdf/22-451_7m58.pdf", "new"),
    "rfc9110": ("https://www.rfc-editor.org/rfc/rfc9110.pdf", "new"),
    # Never used either, and not PDFs.
    "census-pop": ("https://www2.census.gov/programs-surveys/popest/tables/2020-2023/state/totals/NST-EST2023-POP.xlsx", "office"),
    "census-statab": ("https://www2.census.gov/library/publications/2011/compendia/statab/131ed/tables/12s0001.xls", "office"),
    "calibre-demo": ("https://calibre-ebook.com/downloads/demos/demo.docx", "office"),
    "pandoc-tables": ("https://github.com/jgm/pandoc/raw/main/test/docx/tables.docx", "office"),
    "python-pptx": ("https://github.com/scanny/python-pptx/raw/master/features/steps/test_files/tbl-cell.pptx", "office"),
    "odf-sample": ("https://github.com/jgm/pandoc/raw/main/test/odt/odt/simpleTableWithHeader.odt", "office"),
}

SHA256 = {
    "attention": "bdfaa68d8984f0dc",
    "bert": "5692a5514787a8c6",
    "lora": "e9a0d3128767db61",
    "adam": "eab9c73ae2ceda88",
    "yolo": "54bcd2dd05dc6188",
    "bitcoin": "b1674191a88ec5cd",
    "apple-fy24q4": "af96460183304842",
    "fomc-projections": "2811d15aface9e94",
    "fomc-statement": "e5a3eb8cf61b90c2",
    "ne555": "888b3cd9613bbd63",
    "w4": "e60e3af7512073bf",
    "loper": "12f5ea0750048867",
    "rfc9110": "60b30efa10489008",
    "census-pop": "aec49456a006a06b",
    "census-statab": "f5181761dd92659a",
    "calibre-demo": "269329fc7ae54b3f",
    "pandoc-tables": "f91cb3d4c5505a59",
    "python-pptx": "02df45aad4927c4c",
    "odf-sample": "b41f58b9667788bf",
}

CHECKS = {
    "attention": [
        ("row", ["GNMT + RL [38]", "24.6", "39.92"]),
        ("row", ["ConvS2S Ensemble [9]", "26.36", "41.29"]),
        ("row", ["Transformer (big)", "28.4", "41.8"]),
        ("row", ["base", "6", "512", "2048", "8", "64", "64", "0.1", "0.1", "100K", "4.92", "25.8", "65"]),
        ("row", ["big", "6", "1024", "4096", "16", "0.3", "300K", "4.33", "26.4", "213"]),
        ("heading", "6 Results"),
        ("heading", "6.1 Machine Translation"),
        ("heading", "6.3 English Constituency Parsing"),
        ("order", ["Residual Dropout", "Label Smoothing", "On the WMT 2014 English-to-German", "On the WMT 2014 English-to-French", "To evaluate the importance of different components"]),
    ],
    "bert": [
        ("row", ["Pre-OpenAI SOTA", "80.6/80.1", "66.1", "82.3", "93.2", "35.0", "81.0", "86.0", "61.7", "74.0"]),
        ("row", ["OpenAI GPT", "82.1/81.4", "70.3", "87.4", "91.3", "45.4", "80.0", "82.3", "56.0", "75.1"]),
        ("heading", "4.2 SQuAD v1.1"),
        ("order", ["We use a batch size of 32", "Results are presented in Table 1", "The Stanford Question Answering Dataset", "Wikipedia containing the answer", "Our best performing system outperforms"]),
        ("text", "obtaining 4.5% and 7.0% respective average accuracy improvement over the prior state of the art"),
    ],
    "lora": [
        ("row", ["GPT-3 (FT)", "175,255.8M", "73.8", "89.5", "52.0/28.0/44.5"]),
        ("row", ["GPT-3 (BitFit)", "14.2M", "71.3", "91.0", "51.3/27.4/43.5"]),
        ("row", ["GPT-3 (LoRA)", "37.7M", "74.0", "91.6", "53.4/29.2/45.1"]),
        ("heading", "5.5 Scaling up to GPT-3 175B"),
        ("heading", "6 Related Works"),
        ("text", "the input distribution to shift further away from the pre-training data distribution"),
    ],
    "adam": [
        ("heading", "2 Algorithm"),
        ("heading", "2.1 Adam's update rule"),
        ("order", ["In section 2 we describe the algorithm", "See algorithm 1 for pseudo-code", "The algorithm updates exponential moving averages", "Note that the efficiency of algorithm 1", "An important property of Adam"]),
        ("text", "be a noisy objective function: a stochastic scalar function that is differentiable"),
        ("item", "Require: α: Stepsize"),
        ("item", "end while"),
    ],
    "yolo": [
        ("heading", "Abstract"),
        ("heading", "1. Introduction"),
        ("heading", "4.2. VOC 2007 Error Analysis"),
        ("heading", "4.3. Combining Fast R-CNN and YOLO"),
        ("order", ["We present YOLO, a new approach", "Humans glance at an image", "More recent approaches like R-CNN use region proposal", "methods to first generate potential bounding boxes", "YOLO is refreshingly simple"]),
        ("order", ["R-CNN, it still falls short of real-time", "The recent Faster R-CNN replaces", "To further examine the differences", "YOLO struggles to localize objects correctly", "The best Fast R-CNN model achieves"]),
        ("row", ["100Hz DPM [31]", "2007", "16.0", "100"]),
        ("row", ["Fast YOLO", "2007+2012", "52.7", "155"]),
        ("row", ["Faster R-CNN ZF [28]", "2007+2012", "62.1", "18"]),
        ("row", ["Fast R-CNN (2007 data)", "66.9", "72.4", ".6"]),
        ("row", ["YOLO", "63.4", "75.0", "3.2"]),
        ("item", "Localization: correct class"),
        ("text", "we frame object detection as a regression problem to spatially separated bounding boxes"),
    ],
    "bitcoin": [
        ("heading", "Bitcoin: A Peer-to-Peer Electronic Cash System"),
        ("heading", "1. Introduction"),
        ("heading", "4. Proof-of-Work"),
        ("heading", "5. Network"),
        ("text", "we will need to use a proof-of-work system similar to Adam Back's Hashcash"),
        ("item", "New transactions are broadcast to all nodes."),
        ("item", "Nodes accept the block only if all transactions in it are valid"),
        ("order", ["To implement a distributed timestamp server", "The proof-of-work also solves the problem", "To compensate for increasing hardware speed", "The steps to run the network", "Nodes always consider the longest chain"]),
    ],
    "apple-fy24q4": [
        ("row", ["Total net sales", "94,930", "89,498", "391,035", "383,285"]),
        ("row", ["Research and development", "7,765", "7,307", "31,370", "29,915"]),
        ("row", ["Other income/(expense), net", "19", "29", "269", "(565)"]),
        ("row", ["Net income", "14,736", "22,956", "93,736", "96,995"]),
        ("row", ["Diluted", "0.97", "1.46", "6.08", "6.13"]),
        ("row", ["iPhone", "46,222", "43,805", "201,183", "200,583"]),
        ("row", ["Cash and cash equivalents", "29,943", "29,965"]),
        ("row", ["Total current assets", "152,987", "143,566"]),
        ("row", ["Accumulated deficit", "(19,154)", "(214)"]),
        ("row", ["Total liabilities and shareholders' equity", "364,980", "352,583"]),
    ],
    "fomc-projections": [
        ("row", ["Change in real GDP", "2.6", "1.4", "1.8", "1.9", "1.8", "2.5-2.7", "1.2-1.7", "1.5-2.0", "1.8-2.0", "1.7-2.0", "2.5-2.7", "0.8-2.5", "1.4-2.5", "1.6-2.5", "1.6-2.5"]),
        ("row", ["Unemployment rate", "3.8", "4.1", "4.1", "4.1", "4.1", "3.8", "4.0-4.2"]),
        ("row", ["PCE inflation", "2.8", "2.4", "2.1", "2.0", "2.0", "2.7-2.9", "2.2-2.5"]),
        ("row", ["Federal funds rate", "5.4", "4.6", "3.6", "2.9", "2.5", "5.4", "4.4-4.9"]),
        ("text", "The projections for the federal funds rate are the value of the midpoint of the projected appropriate target range"),
    ],
    "fomc-statement": [
        ("text", "the unemployment rate has remained low. Inflation has eased over the past year but remains elevated."),
        ("text", "the Committee decided to maintain the target range for the federal funds rate at 5-1/4 to 5-1/2 percent."),
        ("order", ["Recent indicators suggest", "The Committee seeks to achieve", "In support of its goals", "In assessing the appropriate stance"]),
    ],
    "ne555": [
        ("heading", "5 Specifications"),
        ("heading", "5.1 Absolute Maximum Ratings"),
        ("heading", "5.5 Electrical Characteristics"),
        ("row", ["Supply voltage", "18", "V"]),
        ("row", ["Output current", "±225", "mA"]),
        ("row", ["Storage temperature", "-65", "150", "°C"]),
        ("row", ["Junction-to-ambient thermal resistance", "125.4", "92.2", "125.0", "98.5", "124.5", "164.2", "°C/W"]),
        ("row", ["Junction-to-case (bottom) thermal resistance", "N/A", "14.2", "29.3", "N/A", "N/A", "N/A", "°C/W"]),
        ("row", ["DISCH switch off-state current", "20", "100", "nA"]),
        ("text", "Operation outside the Absolute Maximum Ratings may cause permanent device damage."),
    ],
    "w4": [
        ("row", ["$10,000 - 19,999", "0", "780", "1,780", "1,940", "2,140", "2,220", "2,220", "2,220", "2,220", "2,220", "2,570", "3,570"]),
        ("row", ["$525,000 and over", "3,140", "6,840", "10,540", "13,310", "16,010", "18,590", "21,090", "23,590", "26,090", "28,590", "31,090", "33,590"]),
        ("row", ["$60,000 - 79,999", "1,870", "3,680", "4,830", "5,840", "7,040", "8,240", "8,770", "8,970", "9,170", "9,370", "9,570", "9,700"]),
        ("row", ["$450,000 and over", "3,140", "6,840", "9,880", "12,580", "15,080", "17,580", "20,080", "22,580", "24,730", "26,230", "27,730", "29,230"]),
        ("text", "Complete this step if you (1) hold more than one job at a time, or (2) are married filing jointly and your spouse also works."),
        ("order", ["Use the estimator at", "Use the Multiple Jobs Worksheet on page 3", "If there are only two jobs total", "Under penalties of perjury"]),
    ],
    "loper": [
        ("heading", "SUPREME COURT OF THE UNITED STATES"),
        ("text", "courts have sometimes been required to defer to \"permissible\" agency interpretations of the statutes those agencies administer"),
        ("text", "the reviewing courts applied Chevron's framework to resolve in favor of the Government challenges by petitioners"),
        ("order", ["The Court granted certiorari in these cases", "Held: The Administrative Procedure Act requires", "Article III of the Constitution assigns", "The only way to \"ensure that the law", "delivered the opinion of the Court, in which"]),
    ],
    "rfc9110": [
        ("heading", "1. Introduction"),
        ("heading", "1.1. Purpose"),
        ("text", "is a family of stateless, application-level, request/response protocols that share a generic interface"),
        ("item", "B.3. Changes from RFC 7231"),
        ("order", ["is a family of stateless", "HTTP hides the details of how a service is implemented", "servers do not need to be aware of each client's purpose"]),
    ],
    "census-pop": [
        ("row", ["United States", "331464948", "331526933", "332048977", "333271411", "334914895"]),
        ("row", ["West", "78594982", "78661381", "78602026", "78759506", "78896805"]),
        ("text", "Annual Estimates of the Resident Population for the United States, Regions, States, District of Columbia, and Puerto Rico"),
    ],
    "census-statab": [
        ("row", ["1790 (August 2)", "3929214", "4.5", "(X)", "(X)", "891364", "864746", "24065"]),
        ("row", ["1810 (August 6)", "7239881", "4.3"]),
        ("text", "Revised to include adjustments for underenumeration in southern states; unrevised number is 38,558,371"),
    ],
    "calibre-demo": [
        ("heading", "Demonstration of DOCX support in calibre"),
        ("heading", "Text Formatting"),
        ("heading", "Inline formatting"),
        ("heading", "Paragraph level formatting"),
        ("row", ["Pens", "3"]),
        ("row", ["Highlighter", "2 colors"]),
        ("order", ["This document demonstrates the ability", "To see the DOCX conversion in action", "This document has embedded the Ubuntu font family", "For the lovers of poetry amongst you"]),
    ],
    "pandoc-tables": [
        ("heading", "A table, with and without a header row"),
        ("row", ["Name", "Game", "Fame", "Blame"]),
        ("row", ["Ryan Braun", "Baseball", "Moderate", "Steroids"]),
        ("row", ["Sinple", "Table"]),
        ("row", ["Multiparagraph", "Full"]),
    ],
    "python-pptx": [
        ("row", ["having custom margins", "vert anchor is inherited", "vert anchor is top", "vert anchor is bottom"]),
    ],
    "odf-sample": [("row", ["A", "B", "C"]), ("row", ["1", "2", "3"])],
}


def fetch(folder):
    folder = pathlib.Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    for name, (url, _) in FILES.items():
        path = folder / (name + (pathlib.Path(url).suffix if "arxiv" not in url else ".pdf"))
        if not path.exists():
            request = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            path.write_bytes(urllib.request.urlopen(request, timeout=60).read())
        if hashlib.sha256(path.read_bytes()).hexdigest()[:16] != SHA256[name]:
            print("not the file the checks were written for:", path)


if __name__ == "__main__":
    fetch(sys.argv[1])
