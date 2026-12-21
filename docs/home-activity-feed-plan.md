# Home activity feed implementation plan

## Goal

Replace Home's separate workflow activity and media request sections with a single read-only chronological feed below the existing overview and summary tiles. Replace the workflow count tile with a media request count tile.

## Backend

- Extend the addon contract so enabled addons can provide recent activity. GitHub supplies workflow runs; Seerr supplies the signed-in person's requests using their existing media session.
- Aggregate recent entries newest first with a bounded initial result. Fetch providers independently so a failure in one does not hide results from the other.
- Define a small feed entry with a stable ID, timestamp, title, optional detail, source and semantic status.
- Keep the existing authorization and session boundaries. Respect existing Home layout placements for the corresponding providers and document their behavior.
- Assemble the feed from existing upstream data; do not introduce an event database or background collection.

## iOS

- Replace the existing workflow activity and media request sections with a single native feed. Entries are read-only and have no tap action.
- Replace the Workflows count tile with a Media requests count tile, counting each loaded personal request once. Retain the other overview and summary tiles.
- Use the existing native appearance, light and dark palettes, accessibility behavior and pull-to-refresh interaction.
- Present an empty state for no activity and indicate partial or complete provider failures while retaining successful results.

## Validation

- Test merging, chronological ordering, limits, empty results and partial provider failures.
- Test that media activity is scoped to the signed-in user and a missing media session does not prevent workflow activity.
- Verify refresh, media count, light and dark appearance, accessibility sizing and existing summary tiles. Run relevant backend and Swift checks.

This plan deliberately avoids a general-purpose UI engine and a separate event store.
