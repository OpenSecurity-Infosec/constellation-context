#!/usr/bin/env python3
"""Run every test in several processes at once.

  Scripts/test-shards.py [processes] [-- swift build flags]

Most tests need the main thread, so one process uses little more than one core
however many there are. The tests are built once, then whole suites are dealt out
to separate processes. In each of them one test runs after the other: hundreds
at once share one main thread, a turn of it can take minutes, and then time
limits run out and settings one test changes show up in another. Prints one result line for each process, every issue, and
one last line. Logs stay in .build/shards. A process that runs longer than
CONTEXT_TEST_LIMIT seconds (default 1800) is stopped and counts as failed.
"""
import collections
import os
import re
import subprocess
import sys
import time

DEV = subprocess.run(["xcode-select", "-p"], capture_output=True, text=True).stdout.strip()
# Full Xcode keeps these in its toolchain and platform, the Command Line Tools directly.
TOOLS = [DEV + "/Toolchains/XcodeDefault.xctoolchain/usr", DEV + "/usr"]
HELPER = next((path for path in (tools + "/libexec/swift/pm/swiftpm-testing-helper" for tools in TOOLS)
               if os.path.exists(path)), "")
PLATFORM = DEV + "/Platforms/MacOSX.platform/Developer"
if os.path.isdir(PLATFORM):
    os.environ["DYLD_FRAMEWORK_PATH"] = PLATFORM + "/Library/Frameworks"
    os.environ["DYLD_LIBRARY_PATH"] = PLATFORM + "/usr/lib"


def main():
    args = sys.argv[1:]
    flags = args[args.index("--") + 1:] if "--" in args else []
    count = int(args[0]) if args and args[0].isdigit() else max(2, (os.cpu_count() or 4) * 3 // 4)
    limit = int(os.environ.get("CONTEXT_TEST_LIMIT", "1800"))
    begun = time.time()
    if not HELPER:
        print("Test run did not start: this toolchain has no Swift Testing helper")
        return 2
    if subprocess.run(["swift", "build", "--build-tests", *flags]).returncode:
        print("Test run did not start: the build failed")
        return 2
    folder = subprocess.run(["swift", "build", "--show-bin-path"], capture_output=True, text=True).stdout.strip()
    bundles = [name for name in os.listdir(folder) if name.endswith("PackageTests.xctest")]
    if len(bundles) != 1:
        print(f"Test run did not start: {len(bundles)} test bundles in the build folder")
        return 2
    program = os.path.join(folder, bundles[0], "Contents/MacOS", bundles[0].removesuffix(".xctest"))
    base = [HELPER, "--test-bundle-path", program, program, "--testing-library", "swift-testing"]
    listed = subprocess.run([*base, "--list-tests"], capture_output=True, text=True)
    suites = collections.Counter(
        line.split("/")[0] for line in (listed.stdout + listed.stderr).splitlines()
        if re.match(r"\w+\.\S", line) and "(" in line)
    if not suites:
        print("Test run did not start: no tests were found")
        return 2
    # Largest first, each to the process with the least to do.
    parts, load = [[] for _ in range(count)], [0] * count
    for suite, tests in sorted(suites.items(), key=lambda item: (-item[1], item[0])):
        least = load.index(min(load))
        parts[least].append(suite)
        load[least] += tests
    logs = ".build/shards"
    os.makedirs(logs, exist_ok=True)
    for name in os.listdir(logs):
        os.remove(os.path.join(logs, name))
    print(f"{sum(suites.values())} tests in {len(suites)} suites, {count} processes", flush=True)
    running = []
    for number, part in enumerate(parts):
        if part:
            log = open(f"{logs}/{number}.log", "w")
            only = "^(" + "|".join(map(re.escape, part)) + ")(/|$)"
            running.append((number, log, time.time(),
                            subprocess.Popen([*base, "--no-parallel", "--filter", only], stdout=log, stderr=subprocess.STDOUT)))
    ran = issues = 0
    failed = []
    finished = []
    while running:
        time.sleep(1)
        for job in list(running):
            number, log, start, process = job
            late = process.poll() is None and time.time() - start > limit
            if late:
                process.kill()
                process.wait()
            if process.poll() is None:
                continue
            running.remove(job)
            log.close()
            text = open(log.name, errors="replace").read()
            # A run can end early with exit code 0, so it counts only with its last line.
            end = re.findall(r"^. Test run with (\d+) tests?.*$", text, re.M)
            line = re.findall(r"^. Test run with .*$", text, re.M)
            ran += int(end[-1]) if end else 0
            if process.returncode or not end:
                failed.append(number)
            why = line[-1] if line else ("stopped at the time limit" if late else "ended without a result")
            print(f"process {number}: {time.time() - start:.0f}s, exit {process.returncode}, {why}", flush=True)
            finished.append((number, text, bool(end)))
    for number, text, ended in sorted(finished):
        for line in text.splitlines():
            if line.startswith("✘ Test ") and " recorded an issue" in line:
                issues += 1
                print(f"[{number}] {line[:600]}")
        if not ended:
            started = set(re.findall(r"^◇ Test (\w+\([^)]*\)) started", text, re.M))
            done = set(re.findall(r"^[^◇] Test (\w+\([^)]*\)) (?:with \d+ test cases? )?(?:passed|failed|skipped)", text, re.M))
            print(f"[{number}] never finished: {', '.join(sorted(started - done)[:20]) or 'unknown'}")
            print("\n".join(f"[{number}] {line}" for line in text.splitlines()[-5:]))
    missing = sum(suites.values()) - ran
    good = not failed and missing <= 0
    print(f"{'✔' if good else '✘'} Test run with {ran} tests in {len(suites)} suites "
          f"{'passed' if good else 'failed'} after {time.time() - begun:.0f} seconds with {issues} issues"
          + (f", {missing} tests did not report" if missing > 0 else "") + ".")
    return 0 if good else 1


sys.exit(main())
