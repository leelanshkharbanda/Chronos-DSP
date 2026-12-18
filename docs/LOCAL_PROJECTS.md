# Local project storage

`Chronos.Project.Store` owns local names, notes, manual saves, autosaves, and
backups. It uses the strict [portable project format](PORTABLE_PROJECT.md) for
simulation data. It does not read or write named scenes.

## Local adapter contract

Only a trusted desktop adapter can select the store directory. Use a dedicated
`projects` child under the per-user application data directory. Do not let a
URL, request parameter, project file, or project name pick the directory.
Project IDs are opaque. Names and notes are display text, not filenames.
The public demo does not instantiate or expose this store.

| API | Result |
| --- | --- |
| `open(root)` | Open or create a private store. Its parent must exist. |
| `new(project, name, notes)` | Start an unsaved draft with a new ID. |
| `edit(draft, expected_revision, attrs)` | Edit the project, name, or notes. Only changed values advance the draft revision. |
| `dirty?(draft)` | Compare the whole draft with its last manual save. This includes settings, geometry, selected case, checkpoint, and notes. |
| `save(store, draft)` | Publish the draft as the current manual save. Keep the previous manual save as a backup. |
| `save_as(store, draft, name)` | Save under a new ID. |
| `autosave(store, draft)` | Write a private recovery copy. Leave the manual save and its backup alone. |
| `list(store)` | Return local names, saved revisions, and candidate recovery and backup revisions. No replay or full checkpoint validation runs during listing. |
| `open_project(store, id)` | Open the manual save only. Open its `snapshot.project` with `Chronos.Project.open_session/2`. |
| `recover_as(store, id, offered_revision, name)` | Validate the offered autosave and save it under a new ID. Preserve the original, even when the copy fails. |
| `backup_as(store, id, offered_revision, name)` | Validate the offered backup and save it under a new ID. |
| `import(store, portable_bytes, name, notes)` | Validate the input fully, then create a new local project. |
| `portable(draft)` | Export the current draft to JSON for `chronos-run`. Local names and notes do not travel. |

Use the returned draft after each successful edit, save, or autosave. Keep the
draft in the same adapter session and retain its revision for queued edit
events. Store writes check the on-disk generation separately. Handle a
`:conflict` by reopening or using Save As to keep work as a copy. If a newer
autosave exists when the manual save opens, that draft reports
`:recovery_pending` on a write. Recover the autosave as a copy, or use Save As
to continue from the manual save. Neither choice deletes the original autosave.

Project notes are limited to 4,096 UTF-8 bytes and names to 160 UTF-8 bytes.
The portable payload is limited to 8 MiB. No project can bring a path to a
source scene, an import dependency, or a file to overwrite.

## Write and recovery guarantees

Each write synchronizes a new snapshot and a small commit record before making
the record visible. A hard link publishes the next commit record only if its
name does not already exist. A stale writer, even in another Erlang VM, cannot
replace the record. On Unix the store also synchronizes the containing
directory. A failed sync after publication returns `:durability_uncertain`.
Reopen before retrying.

Interruption before publication cannot change the manual save, backup, or
autosave. The store ignores files that were left unreferenced after a crash.
The active commit references at most one manual save, one previous manual
save, and one autosave. The store retires obsolete snapshots after publishing
a commit. It retains small commit records to prevent stale writers from reusing
old generation numbers. Crash-orphan cleanup and commit history compaction
are not implemented.

The local store format remains version 1. Portable projects use version 1
without an RF experiment and version 2 when a case carries one. Opening or
importing a version 1 project does not upgrade it. To try version 2 without
replacing a saved project, measure an RF experiment, then choose **Save As**.
Unsupported versions report `:incompatible_version`. An interrupted Save As
cannot replace the source project.

Tests on Apple silicon macOS cover abrupt VM exit, disk-full injection, a
two-VM write race, overlapping reads and writes, a study larger than 2 MB, and
exact checkpoint continuation through ten subsequent ticks. Writable storage
needs a local filesystem with atomic, fail-if-present hard links. A filesystem
without those semantics is not supported. On Unix the store rejects group and
world permission bits and refuses symlink files and project directories.
On Windows the trusted launcher must select a private directory with an
appropriate inherited ACL. Windows and Linux behavior, power-loss durability,
and long-running storage use still need qualification.

## Using projects in Studio

From the authenticated desktop start page, choose **Open projects**. New starts a paused
workbench; Open shows the manual save and any backup or recovery copy. Recent
saves are ordered by the saved snapshot's modification time. The public site
does not expose project routes.

**Save** commits the current project, including its cases and notes.
**Save As** writes a new local project. To store a particular playback frame,
use **Capture frame as new case**; walking the timeline alone does not edit or
autosave the project. Confirmed input changes and notes schedule a debounced
recovery write without replacing the manual save. If another tab wrote the
same project, reopen the saved version or use Save As instead of overwriting it.

**Recover as copy** compares the newest autosave with the manual save and
opens a new ID, keeping both originals. **Restore backup as copy** follows
the same rule. Import makes a new project; Export saved JSON exports the
offered manual revision only and leaves local names and notes on this computer.

### Capture a portable RF experiment

1. Pause the clock. Open **Properties → RF Experiment → Set up RF experiment**.
2. Choose the physical receiver and serving transmitter. Set the waveform
   policy and the transmitter values. For synchronized sources, choose the
   same modulation for every transmitter. Selecting **Timing-aligned** with
   the common waveform records source policy version 2; all other source
   choices retain version 1.
3. Select **Measure tick** to sample without stepping. The result identifies
   the receiver, serving transmitter, sample tick, and renderer. Open the
   raw and corrected I/Q tables to inspect the samples. Failed timing keeps
   raw I/Q but has no corrected samples or BER.
4. Select **Pin baseline** to keep the RF reading as an immutable project
   case, without replacing the original baseline. Continue editing the
   working case or open the pinned RF case from **Cases & project files**.
5. Select **Save As** to keep the source project unchanged, or **Save** to
   commit the current project. Export the saved JSON and run
   `chronos-run PROJECT` to reproduce the selected case.

The stage and its ordinary plots are a raw geometry preview. If you change
geometry, play or step, or edit RF inputs, the previous RF reading is marked
stale. Measure again before saving or pinning the current frame. The project
does not replace an accepted RF checkpoint with an unmeasured stage edit.
Choose **Use raw scene preview instead** to leave the RF workflow.
