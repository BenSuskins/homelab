---
version: alpha
name: Homelab iOS
description: Visual design for the native homelab dashboard.
colors:
  canvas: '#101014'
  surface: '#1E1E26'
  surface-raised: '#2C2C37'
  border: '#353540'
  border-strong: '#777786'
  text-primary: '#F7F7FC'
  text-secondary: '#C1C1CD'
  text-tertiary: '#A0A0AF'
  accent: '#78B9FF'
  accent-muted: '#20344F'
  positive: '#78D99A'
  warning: '#FFC17B'
  negative: '#FF9BA4'
  in-progress: '#C1ABFF'
typography:
  title:
    fontFamily: SF Pro
    fontWeight: 600
  headline:
    fontFamily: SF Pro
    fontWeight: 600
  metric:
    fontFamily: SF Pro
    fontWeight: 600
  section-label:
    fontFamily: SF Pro
    fontWeight: 600
  mono:
    fontFamily: SF Mono
  mono-small:
    fontFamily: SF Mono
rounded:
  corner: 22px
  inner-corner: 12px
spacing:
  gutter: 20px
  card-padding: 14px
  card-spacing: 10px
  section-spacing: 24px
  row-spacing: 12px
  row-padding: 12px
  hairline: 1px
---

## Overview

Homelab shows what needs attention, what changed, and which action is available. The iOS dashboard groups current readings in compact cards and leads to detail from the relevant reading.

## Colors

Use the canvas, surface, and raised surface in that order. Use the text ramp for the title, its supporting detail, and quiet metadata. Keep essential text legible on the surface it sits on.

Use the accent for actions and selection. Use the status color with a symbol or a word. Show successes and healthy readings in green, failures in pink, warnings in amber, and queued or running work in violet. Use neutral text with an explicit label for unknown or missing readings.

## Themes

Respect the profile’s System, Light, and Dark setting. Resolve the palette once at the root and read it from the environment. Use the corresponding live colors inside presented sheets.

| Role | Light |
| --- | --- |
| Canvas | `#F1F0F6` |
| Surface | `#FFFFFF` |
| Surface raised | `#E8E7EF` |
| Border | `#DEDDE6` |
| Border strong | `#838391` |
| Text primary | `#191921` |
| Text secondary | `#52525F` |
| Text tertiary | `#626270` |
| Accent | `#005DBF` |
| Accent muted | `#E4EFFF` |
| Positive | `#21663D` |
| Warning | `#854900` |
| Negative | `#A12F45` |
| In progress | `#6042A5` |

## Typography

Use the system large title in bold for screen headings. Use the shared semibold section label and the headline style for row titles. Use subheadline for supporting text and footnote for compact metadata and pills. Keep metrics in tabular digits. Use the shared monospaced style for raw logs and code.

Preserve Dynamic Type. Wrap supporting labels and stack metric tiles at accessibility text sizes.

## Layout

Keep the screen header above the scroll. Align it and the body to the shared gutter. Use the section gap between groups and the smaller card gap within each group.

Keep Home, Deployments, Health, and Media in the native tab bar. Open Profile from the screen header. Keep pull requests inside Deployments and logs within Health. Keep Media discovery, arrivals, and requests in the Media navigation stack.

## Elevation & Depth

Keep content on solid palette surfaces. Reserve system material for floating navigation and toolbar controls. Let the native tab bar and sheets supply their own depth and motion. Respect Reduce Transparency and Reduce Motion.

## Shapes

Use the shared continuous corner on cards and the inner corner on inset surfaces. Use circles around dashboard symbols and capsules for pills and selected ranges.

## Components

- **Dashboard tile.** Place the tinted symbol on the left and the tabular value on the right. Put the label and its detail below. Use a quiet wash of the symbol tint over the card surface.
- **Dashboard link.** Align a tinted symbol badge, a title and supporting line, and a quiet trailing chevron. Keep the row as one accessible target.
- **Activity feed.** Lead with the event's symbol tinted by status, then the title and detail. Put the status pill above the relative time. Rows have no tap action. Stack each row at accessibility text sizes.
- **Workflow action.** Put the work trigger in an accent capsule beside the current run status. Keep the external run link separate.
- **Status and feedback.** Pair the status pill with the item it describes. Keep the last good reading visible during refresh. Place Retry beside failures, and show the last successful read time for stale data.
- **Charts.** Keep metric sparklines next to their values. Use a stepped line for failed-service counts. Keep the full chart's metric name and units visible.
