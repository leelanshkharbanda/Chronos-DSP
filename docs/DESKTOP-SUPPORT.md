# Local support and update verification

Nothing runs at startup. These are optional commands in a staged Unix release:

```sh
./bin/chronos-support diagnostics
./bin/chronos-support diagnostics --output ./chronos-support.json
./bin/chronos-support verify-update release.tar.gz manifest.json manifest.sig
```

Preview writes only to standard output. Save creates the file you name, refuses
to replace an existing file, and uses mode 0600 on Unix. These commands do not
start the Studio or write into the install, project or scene directories. The
support report contains the product and runtime versions, OS family, kernel
major version, CPU architecture and whether the native DSP library loaded.
It does not contain paths, environment variables, logs, secret values, project
names, project contents or launch information. Inspect the report before
sharing it; the command never sends it. A support report checks whether the
library loaded, not whether the machine passed an install or benchmark trial.

## Match and replay a support report

1. Use the reviewed support snapshot and record the command and public exit
   status or result code. For a replay difference, record the case, receiver,
   tick or range, and the expected and observed values with units. Omit local
   paths. Do not ask for a user's project files or logs.
2. Match an already saved archive or detached bundle manifest SHA-256 against
   the corresponding [release record](RELEASE-GATES.md), and record its exact
   source revision, OS and architecture. A digest identifies bytes; it does
   not establish trust. If there is no saved build identifier or no exact
   match, mark the report **unmatched**. A matching product version is not
   enough.
3. On the matched macOS or Linux bundle, repeat the command offline and record
   whether the symptom recurs. For replay, first run the supplied
   [one-wall control](HEADLESS.md#reproduce-the-wall-comparison) with the
   bundled runner. Use the worksheet's golden-control output names for
   `baseline` and `concrete-wall`, receiver `rx1`, and ticks `7:17`. From the
   source checkout, apply the
   [control acceptance check](labs/one-wall/facilitator.md#evidence-and-scoring)
   to that output folder:

   ```sh
   python3 scripts/verify_wall_replay.py \
     examples/projects/open-field-wall.chronos.json /path/to/control-outputs
   ```

   Record whether the verifier exits 0, separately from the support symptom.
   A passing control is not a reproduced report; use a separate synthetic
   example if the symptom needs different inputs.

## Verify an update you already have

Verification is offline. Obtain the archive and its detached manifest and
signature through your distributor's approved channel. Do not obtain a public
key from the candidate. The verifier accepts only a distributor public key
pinned in the **installed application**. No distributor key is pinned in this
trial build, so every candidate returns `no_trusted_update_key`. A checksum
alone does not make a file trusted.

A version 1 manifest lists exactly:

- `schema_version`: integer 1.
- `product`: `chronos`.
- `os`, `architecture`: `macos`/`arm64`, `linux`/`x86_64`, or
  `windows`/`x86_64`. A candidate must target the running platform.
- `version`: a semantic version newer than the installed version.
- `archive_bytes`: exact positive byte count, at most 2 GiB.
- `archive_sha256`: the lowercase hexadecimal SHA-256 of the exact archive bytes.

The 64-byte detached Ed25519 signature covers the exact manifest bytes,
including whitespace. The manifest is limited to 8 KiB. Repeated fields,
additional fields, invalid signatures, platform or version mismatches, unreadable
files, or a size/hash failure cannot produce a verified result. Successful
verification attests only to the signed manifest and the bytes read at that
moment. It does not extract the archive, execute it, validate an OS installer
signature, activate an update, or authorize a later file at the same path.
An installer must reverify whichever immutable bytes it actually installs
and independently stage and validate the targeted release before activation.
This command is not the signed installer, rollback, discovery or update
distribution workflow. No Windows executable or signed update is qualified here.

Exit 0 reports a preview, successful local save, or `verified_only`.
Exit 2 means invalid arguments; exit 3 means verification rejected;
exit 4 means there was a local output problem; exit 5 means support runtime
failed. If exit 4 reports `output_unconfirmed`, some or all of the report may
have been written. Check the destination you chose before retrying. Responses
include a public result code or the allowlisted report and do not echo paths.
