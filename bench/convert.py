"""Runs a converter on every file in FILES: python convert.py TOOL FILES OUT"""

import asyncio, importlib.metadata, pathlib, sys, time


def markitdown():
    from markitdown import MarkItDown

    md = MarkItDown()
    return lambda path: md.convert(path).text_content


def xberg(layout=False):
    import xberg as x

    config = x.ExtractionConfig(output_format="markdown", use_cache=False)
    if layout:
        config = x.ExtractionConfig(
            output_format="markdown", use_cache=False, layout=x.LayoutDetectionConfig(), use_layout_for_markdown=True
        )

    async def run(path):
        return (await x.extract(x.ExtractInput(kind="uri", uri=path), config)).results[0].content

    return lambda path: asyncio.run(run(path))


def pymupdf4llm():
    import pymupdf4llm as p

    return lambda path: p.to_markdown(path, use_ocr=False)


TOOLS = {"markitdown": markitdown, "xberg": xberg, "xberg-layout": lambda: xberg(True), "pymupdf4llm": pymupdf4llm}

if __name__ == "__main__":
    tool, files, out = sys.argv[1:]
    convert = TOOLS[tool]()
    out = pathlib.Path(out, tool)
    out.mkdir(parents=True, exist_ok=True)
    print(tool, importlib.metadata.version(tool.split("-")[0]), flush=True)
    for path in sorted(pathlib.Path(files).iterdir()):
        start = time.perf_counter()
        try:
            text = convert(str(path))
        except Exception as error:
            text = ""
            print("ERROR", path.stem, repr(error)[:300], flush=True)
        print(f"{path.stem}\t{time.perf_counter() - start:.2f}", flush=True)
        (out / f"{path.stem}.md").write_text(text)
