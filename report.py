#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Andrii Co.
# SPDX-License-Identifier: PolyForm-Small-Business-1.0.0
"""Says what a build proved, for prove.sh.

    report.py places PREFIX         copies Bazel's output, with the places of errors from the repository's folder
    report.py query EVENTS          prints the Bazel query for what was built and all below it
    report.py report EVENTS GRAPH   writes the job's summary and outputs, and exits 0 if the job may pass

EVENTS is Bazel's --build_event_json_file, and GRAPH that query's streamed_jsonproto. A green build alone doesn't mean
that everything is proved: a rule can say `proved = False`, or leave modules out with `unproved`. Those are read from
the rules themselves, for the crates below too, so a comment or a macro can't hide them.
"""

import json
import os
import re
import secrets
import sys
from pathlib import Path

CRATES = {"_library", "_binary", "_conditional_binary", "_hosted_binary"}
# Bazel's canonical names, which no other module can take: Rattle's own, and the repositories that its extensions make.
TOOLCHAIN = ("@@rattle+//", "@@rattle++")
HARNESSES = {"@@rattle+//bazel/harness:plain.rt", "@@rattle+//bazel/harness:with_io.rt"}


def places(prefix):
    """GitHub shows ten annotations of a step, and Bazel gives an error once for a crate and again for its tests' copy.
    So only the first of the same errors keeps the form that setup-rattle's problem matcher reads."""
    error, seen = "", set()
    for line in sys.stdin:
        if line.startswith("error: "):
            error = line
        elif m := re.fullmatch(r"( *--> )([^/\s].*:\d+:\d+)\n", line):
            again = " (again)" if (error, m[2]) in seen else ""
            seen.add((error, m[2]))
            line = f"{m[1]}{prefix}{m[2]}{again}\n"
        print(line, end="", flush=True)


def lines_of(path):
    for line in Path(path).read_text().splitlines():
        if line.strip():
            yield json.loads(line)


def read_events(path):
    """Each target that Bazel tried with whether it was built, and each test with how it ended."""
    built, tests = {}, {}
    for event in lines_of(path):
        ident = event.get("id", {})
        if event.get("aborted", {}).get("reason") == "SKIPPED":
            continue  # It isn't for this platform.
        if "targetCompleted" in ident:
            built[ident["targetCompleted"]["label"]] = bool(event.get("completed", {}).get("success", False))
        elif "testSummary" in ident:
            tests[ident["testSummary"]["label"]] = event.get("testSummary", {}).get("overallStatus", "NO_STATUS")
        elif "targetConfigured" in ident and "aborted" in event:
            built[ident["targetConfigured"]["label"]] = False
    return built, tests


def read_graph(path):
    """The crates by label, without the toolchain's own and what rattle_test adds. Each has its class and attributes.

    A crate's copy with its tests is known by `keeps_tests`, which only rattle_library and rattle_binary can set, and a
    test's program by its root, which is the toolchain's. A name could be anybody's.
    """
    crates = {}
    for item in lines_of(path):
        rule = item.get("rule", {})
        label, kind = rule.get("name", ""), rule.get("ruleClass", "")
        label = label.removeprefix("@@") if label.startswith("@@//") else label
        if kind not in CRATES or label.startswith(TOOLCHAIN):
            continue
        attributes = {}
        for a in rule.get("attribute", []):
            attributes[a["name"]] = a.get("booleanValue", a.get("stringListValue", a.get("stringValue")))
        # Other rules, like antt_library's, have the name _library too. A crate's always has `keeps_tests`.
        if kind == "_library" and "keeps_tests" not in attributes:
            continue
        if attributes.get("keeps_tests") is True or attributes.get("root") in HARNESSES:
            continue
        crates[label] = (kind, attributes)
    return crates


def why_unproved(kind, attributes):
    """Why a crate isn't wholly proved, or None."""
    if kind == "_hosted_binary":
        return "calls foreign code, and has no verdict"
    if kind != "_conditional_binary" and attributes.get("proved") is not True:
        return "`proved = False`"
    modules = attributes.get("unproved") or []
    if modules:
        return "leaves out " + ", ".join(f"`{m}`" for m in modules)
    return None


def output(name, value):
    mark = secrets.token_hex(16)
    with open(os.environ["GITHUB_OUTPUT"], "a") as f:
        f.write(f"{name}<<{mark}\n{value}\n{mark}\n")


def report(events, graph):
    built, tests = read_events(events)
    crates = read_graph(graph)
    status = int(os.environ["BAZEL_STATUS"])
    allowed = os.environ.get("INPUT_ALLOW_UNPROVED") == "true"
    taken = os.environ.get("INPUT_RECHECK") != "true"

    unproved = {label: why for label, (kind, a) in crates.items() if (why := why_unproved(kind, a))}
    proved = [label for label in crates if built.get(label) and label not in unproved]
    # Axioms of the logic, and the foreign contracts that a program's verdict assumes.
    axioms = sorted({f"{label}: {axiom}" for label, (_, a) in crates.items() for axiom in a.get("axioms") or []})
    failed = sorted(label for label, ok in built.items() if not ok)
    lost = sorted(label for label, how in tests.items() if how not in ("PASSED", "FLAKY"))

    problem = None
    if status != 0:
        result, problem = "failed", "Bazel failed: " + (", ".join((failed + lost)[:5]) or f"exit {status}")
    elif int(os.environ["QUERY_STATUS"]) != 0:
        # Without all of the rules, it can't be said that nothing is unproved.
        result, problem = "failed", "everything was built, but Bazel can't say what is below it"
    elif not crates:
        # A target pattern that matches no Rattle code would pass, and prove nothing.
        result, problem = "failed", "none of the targets is a Rattle crate, so nothing was proved"
    elif unproved:
        result = "unproved"
        if not allowed:
            problem = "not everything is proved: " + ", ".join(sorted(unproved)[:5])
    else:
        result = "proved"

    release = Path(os.environ["RATTLE_BUNDLE"], "RELEASE").read_text().strip()
    heading = {"proved": "Proved", "unproved": "Built, but not all of it is proved", "failed": "Not proved"}[result]
    text = [f"### {heading}", "", "| | |", "|---|---|", f"| Crates proved | {len(proved)} |"]
    if tests:
        text.append(f"| Tests | {len(tests) - len(lost)} of {len(tests)} targets passed |")
    text += [
        f"| Axioms | {len(axioms) or 'none'} |",
        f"| Logic and standard library | {'the release’s recorded results' if taken else 'checked in this run'} |",
        f"| Time | {os.environ['SECONDS_TAKEN']} s |",
        f"| Toolchain | {release} |",
    ]
    for title, items in [
        ("Failed", [f"`{x}`" for x in dict.fromkeys(failed + lost)]),
        ("Not wholly proved", [f"`{x}`: {why}" for x, why in sorted(unproved.items())]),
        ("Axioms that verdicts depend on", [f"`{x}`" for x in axioms]),
    ]:
        if items:
            text += ["", f"**{title}**", "", *(f"- {x}" for x in items)]
    summary = "\n".join(text) + "\n"
    print(summary)
    if path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(path, "a") as f:
            f.write(summary)

    output("result", result)
    output("proved", len(proved))
    output("unproved", "\n".join(sorted(unproved)))
    output("axioms", "\n".join(axioms))
    if unproved and allowed:
        print(f"::warning title=prove-rattle::{len(unproved)} crates aren't wholly proved, which allow-unproved lets pass")
    if problem:
        print(f"::error title=prove-rattle::{problem}")
        return 1
    return 0


def main():
    match sys.argv[1:]:
        case ["places", prefix]:
            places(prefix)
            return 0
        case ["query", events]:
            labels = sorted(read_events(events)[0])
            print("deps(set(" + " ".join(f'"{x}"' for x in labels) + "))")
            return 0
        case ["report", events, graph]:
            return report(events, graph)
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
