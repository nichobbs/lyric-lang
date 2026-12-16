#!/usr/bin/env python3
"""Runs the `run:` steps of one ci.yml job outside GitHub Actions (docs/70 phase 4b, D1122).

The JVM TIR census needs every `--target jvm` build of the JVM CI jobs, with the census file set.  The jobs' own steps are the corpus, so this reads them from ci.yml instead of keeping a second list that
would drift: each step runs in its own `bash -eo pipefail`, its output goes to <out>/step.NNN.log, its exit status
and name to <out>/result.NNN, and an empty <out>/done.NNN marks it finished, so a restarted run resumes after the
last finished step.

  run-ci-job-steps.py <job> <on|off> <out-dir> [--only-jvm] [--target msil]

`on` runs the JVM's only lowering (the typed IR, D1125) with LYRIC_JVM_TIR_CENSUS_FILE=<out>/census.tsv (each build
writes census.tsv.<millis>.<tag>, which jvm-fallback-census.sh reads); `off` is an error for the JVM, which has no AST
baseline.  `--only-jvm` keeps the steps whose script mentions jvm.
`--target msil` is the dotnet analogue (docs/70 phase 4c, D1165): `on` sets LYRIC_MSIL_VIA_TIR=1 and
LYRIC_MSIL_TIR_CENSUS_FILE=<out>/census.tsv (aggregated by msil-fallback-census.sh), `off` sets LYRIC_MSIL_VIA_TIR=0.
Steps with a `${{ }}` expression in their `env:` skip that variable.  Needs PyYAML.
"""
import os
import subprocess
import sys

try:
    import yaml
except ImportError:
    sys.exit("run-ci-job-steps.py needs PyYAML (pip install pyyaml)")


def main() -> int:
    if len(sys.argv) < 4:
        print(__doc__, file=sys.stderr)
        return 2
    job, mode, out = sys.argv[1:4]
    only_jvm = "--only-jvm" in sys.argv[4:]
    msil = "msil" in sys.argv[4:] and "--target" in sys.argv[4:]
    workflow = os.environ.get("CI_WORKFLOW", ".github/workflows/ci.yml")
    with open(workflow) as f:
        doc = yaml.safe_load(f)
    steps = [s for s in doc["jobs"][job].get("steps", []) if "run" in s]
    if only_jvm:
        steps = [s for s in steps if "jvm" in s["run"].lower()]
    os.makedirs(out, exist_ok=True)
    env = dict(os.environ)
    env.setdefault("BUILD_CONFIG", (doc.get("env") or {}).get("BUILD_CONFIG", "Release"))
    env.setdefault("GITHUB_STEP_SUMMARY", "/dev/null")
    if msil:
        env["LYRIC_MSIL_VIA_TIR"] = "1" if mode == "on" else "0"
        if mode == "on":
            env["LYRIC_MSIL_TIR_CENSUS_FILE"] = os.path.abspath(f"{out}/census.tsv")
    elif mode == "on":
        env["LYRIC_JVM_TIR_CENSUS_FILE"] = os.path.abspath(f"{out}/census.tsv")
    else:
        sys.exit("the JVM has only the typed-IR lowering (docs/70 phase 4b, D1438): there is no `off` baseline; use --target msil for the AST baseline")
    failed = 0
    for i, step in enumerate(steps):
        mark = f"{out}/done.{i:03d}"
        if os.path.exists(mark):
            continue
        step_env = dict(env)
        for k, v in (step.get("env") or {}).items():
            if isinstance(v, str) and "${{" in v:
                continue
            step_env[k] = str(v)
        with open(f"{out}/step.{i:03d}.log", "w") as log:
            r = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", step["run"]], env=step_env, stdout=log, stderr=subprocess.STDOUT
            )
        with open(f"{out}/result.{i:03d}", "w") as res:
            res.write(f'{r.returncode}\t{step.get("name", "")}\n')
        open(mark, "w").close()
        if r.returncode != 0:
            failed += 1
    print(f"{job}: {len(steps)} steps, {failed} failed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
