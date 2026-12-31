#!/usr/bin/env python3
"""Compile and run the Swift samples of the README, the site's guides, and the DocC articles against this checkout.

Each page is a test target of its own. Samples that declare a type or a function stay at the top level. The other
samples of a page form one test, in order, so a sample can use what the page showed before it.

Two comments, on a line above a sample, change that:

    <!-- separate example -->        The next statements start a new test.
    <!-- not compiled: <reason> -->  The next sample is skipped.

Samples with the title "Package.swift" are parts of a manifest and are skipped.
"""

import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
PRODUCTS = ["TaskLoom", "TaskLoomTesting"]
DECLARATION = re.compile(
    r"^(@|(public |internal |package |private |final )*(protocol|struct|class|enum|actor|extension|typealias|func)\b)",
    re.MULTILINE)
IMPORT = re.compile(r"^(?:#if canImport\(\w+\)\nimport \w+\n#endif|import \w+)$", re.MULTILINE)
SEPARATE = "<!-- separate example -->"
SKIPPED = re.compile(r"<!-- not compiled: .+ -->")


def samples(page):
    """The Swift samples of a page, as (line number, code, starts a new test)."""
    separate = skip = False
    fence = None
    for number, line in enumerate(page.read_text().splitlines(), 1):
        if fence:
            if line.rstrip() == "```":
                if fence["compiled"]:
                    yield fence["line"], "\n".join(fence["code"]), separate
                    separate = False
                fence = None
            else:
                fence["code"].append(line)
        elif line == SEPARATE:
            separate = True
        elif SKIPPED.fullmatch(line):
            skip = True
        elif re.match(r"\s*```+\s*swift", line, re.IGNORECASE):
            title = re.fullmatch(r'```swift(?: title="([^"]+)")?', line)
            if not title:
                sys.exit(f'{page}:{number}: error: write this fence as ```swift or ```swift title="…", without indentation')
            fence = {"line": number + 1, "code": [], "compiled": not skip and title[1] != "Package.swift"}
            skip = False
        elif skip and line:
            sys.exit(f"{page}:{number}: error: expected the sample that is not compiled")


def source(page):
    imports, declarations, tests = {"import Testing": None}, [], [[]]
    for line, code, separate in samples(page):
        if separate:
            tests.append([])
        declares = DECLARATION.search(code)
        # Imports move to the top of the file: they can't be inside a function, and the compiler can't load
        # some modules imported after #sourceLocation. Empty lines take their place, so line numbers stay.
        imports.update(dict.fromkeys(IMPORT.findall(code)))
        code = IMPORT.sub(lambda match: "\n" * match[0].count("\n"), code)
        located = f'#sourceLocation(file: "{page.relative_to(ROOT)}", line: {line})\n{code}\n#sourceLocation()'
        (declarations if declares else tests[-1]).append(located)
    if not declarations and not any(tests):
        return None
    for index, statements in enumerate(filter(None, tests)):
        body = "\n".join(statements)
        declarations.append(f"@Test func sample{index}() async throws {{\n{body}\n}}")
    return "\n".join(imports) + "\n\n" + "\n\n".join(declarations) + "\n"


def main():
    package = ROOT / ".build/documentation-samples"
    shutil.rmtree(package / "Tests", ignore_errors=True)
    targets = []
    pages = [
        ROOT / "README.md",
        *sorted((ROOT / "Documentation/Site").rglob("*.md")),
        *sorted((ROOT / "Sources").glob("*/*.docc/**/*.md")),
    ]
    for page in pages:
        code = source(page)
        if not code:
            continue
        name = page.parent.name if page.name == "index.md" else page.stem
        name = "Samples_" + re.sub(r"\W", "_", name)
        assert name not in targets, name
        targets.append(name)
        directory = package / "Tests" / name
        directory.mkdir(parents=True)
        (directory / "Samples.swift").write_text(code)

    (package / "Package.swift").write_text(f'''// swift-tools-version: 6.4
import PackageDescription

let products = {json.dumps(PRODUCTS)}
let package = Package(
    name: "DocumentationSamples",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "taskloom-swift", path: {json.dumps(str(ROOT))})],
    targets: {json.dumps(targets)}.map {{
        .testTarget(
            name: $0,
            dependencies: products.map {{ .product(name: $0, package: "taskloom-swift") }},
            swiftSettings: [.enableUpcomingFeature("MemberImportVisibility"), .treatAllWarnings(as: .error)]
        )
    }}
)
''')
    subprocess.run(["swift", "test", "--package-path", package, *sys.argv[1:]], check=True)
    print(f"Ran the samples of {len(targets)} pages.")


if __name__ == "__main__":
    main()
