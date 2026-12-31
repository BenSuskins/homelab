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
  on-accent: '#101014'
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
  card-padding: 16px
  card-spacing: 12px
  section-spacing: 24px
  row-spacing: 12px
  row-padding: 12px
  hairline: 1px
  screen-bottom: 32px
  icon-badge: 32px
  touch-target: 44px
  control-height: 48px
---

## Overview

Homelab shows what needs attention, what changed, and which action is available. The iOS dashboard groups current readings in compact cards and leads to detail from the relevant reading.

## Colors

Use the canvas, surface, and raised surface in that order. Use the text ramp for the title, its supporting detail, and quiet metadata. Keep essential text legible on the surface it sits on.

Use the accent for actions and selection. Use on-accent for text on a solid accent fill, because white is hard to read on the pale dark-mode accent. Use the status color with a symbol or a word. Show successes and healthy readings in green, failures in pink, warnings in amber, and queued or running work in violet. Use neutral text with an explicit label for unknown or missing readings.

Give each dashboard tile the color of its subject on every screen: blue for hosts and CPU, violet for services and load, pink for pull requests and memory, and orange for media requests and disk. Tiles that sit together then differ. When a reading needs attention, pass `alert`. It swaps the symbol for a warning triangle as well as the color, because pink and orange look close to the failure and warning colors.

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
| On accent | `#FFFFFF` |
| Positive | `#21663D` |
| Warning | `#854900` |
| Negative | `#A12F45` |
| In progress | `#6042A5` |

## Typography

Use the styles in `Typeface`, not ad hoc sizes. Use `screenTitle` for screen headings, `sectionLabel` above a group, and `headline` for the title of every row, card and empty state. Use subheadline for supporting text and footnote for compact metadata and pills. Keep metrics in tabular digits. Use the shared monospaced style for raw logs and code.

In widgets, use the four sizes in `WidgetTypeface`: metric, title, body and detail. The smallest is 11 points. Widgets follow the text size setting up to xxLarge, because they cannot scroll.

Fix a size only for a symbol or initials inside a circle that does not grow.

Preserve Dynamic Type. Wrap supporting labels and stack metric tiles at accessibility text sizes.

## Layout

People should not have to work out what lines up, what belongs together or what they can press. Give the same answer on every screen.

Use 2, 4, 8, 12, 16, 20, 24 or 32 for spacing. Use the names in [`Metrics`](../homelab-core/Sources/HomelabCore/Design/Typography.swift) where one fits. Use smaller steps inside a group than between groups.

- On a tab's first page, use `pinnedHeader` for the title and `screenMargins()` for the page below it, so titles, section titles and cards share one left edge.
- On a page that another page opened, use `pushedScreen()` and `screenMargins()`. The system draws the back button and title, and swiping from the edge goes back.
- Put a section title on the page above its card, with the card gap between them. Do not put it inside the card.
- Give cards 16 of padding. Leave 12 between a leading icon and its text.
- Put rows of one kind in a single `RowCard`, not a card each. It draws the lines between them.
- Show one level of detail at a time. A row says what the thing is and how it is getting on. Exact figures, release names and reasons wait for a tap or a page of their own.
- Use `fullWidthStrip()` for anything that scrolls sideways. Items run to the edge of the screen, which shows that there are more.

Keep Home, Deployments, Health, and Media in the native tab bar. Open Profile from the screen header. Keep pull requests inside Deployments and logs within Health. Keep Media discovery, arrivals, and requests in the Media navigation stack.

## Elevation & Depth

Keep content on solid palette surfaces. Reserve system material for floating navigation and toolbar controls. Let the native tab bar and sheets supply their own depth and motion. Respect Reduce Transparency and Reduce Motion.

## Interactions

Follow Apple's guidelines for [sheets](https://developer.apple.com/design/human-interface-guidelines/sheets), [modality](https://developer.apple.com/design/human-interface-guidelines/modality) and [motion](https://developer.apple.com/design/human-interface-guidelines/motion).

- Pulling a sheet down closes it. Never put `refreshable` inside a sheet, because the same pull would refresh instead. Attach `.sheet` after `.refreshable`, or the sheet inherits it.
- Block closing only while a change is being sent.
- Use `sheetCloseButton()` for a sheet that shows something. Use Cancel with Save for one that asks for something. Do not use Done alone.
- Show the grabber on a sheet that has more than one height.
- Prefer the system's own transitions. Keep added motion brief, and use it only to explain a change. Respect Reduce Motion.

## Shapes

Use shape to say what a thing is.

| Shape | Use |
| --- | --- |
| Card corner, 22 | Cards on the page |
| Inner corner, 12 | Artwork, notices, code and panels inside a card |
| Capsule | Anything to press or fill in, and status pills |
| Circle | Icon badges, avatars and icon-only buttons |

## Borders

- Use `RowDivider` between rows, never after the last one. It starts where the text starts and ends at the card's padding.
- Give fields and menus the strong border with `controlField()`, so people can see where to type and choose.
- Do not outline cards. Their colour separates them from the page. `Card` and dashboard tiles add an outline when Increase Contrast is on.

## Icons

Give each meaning one icon, and do not reuse it for something else.

| Meaning | SF Symbol |
| --- | --- |
| Deployments | `shippingbox` |
| Health, and the overall status | `waveform.path.ecg` |
| Media | `play.rectangle.on.rectangle` |
| Media requests | `list.bullet` |
| Hosts | `server.rack` |
| Services | `square.stack.3d.up` |
| Load | `gauge.with.dots.needle.50percent` |
| Log stream | `doc.text` |
| Search logs | `doc.text.magnifyingglass` |
| Pull requests | `arrow.trianglehead.pull` |
| A failure, or something that needs attention | `exclamationmark.triangle.fill` |

The server names the tab icons, in [`layout.go`](../homelab-server/internal/gateway/layout.go). Change them there and in `RootView` together.

## Components

- **Buttons.** Use `.homelabProminent` for the main action in a group and `.homelabCompact` for an action beside the thing it changes. Both dim when they cannot run and react to a press. Keep targets at least 44 points. In a list of long names, put the buttons below the text.
- **Row accessory.** Use a chevron for a row that opens a screen, one that points down for a row that shows more below it, and an arrow for one that leaves the app.
- **Value row.** Use `ValueRow` for a name with its reading at the end, such as "Speed limits" and "Normal".
- **Less common actions.** Put them in a menu behind three dots: in the toolbar for the whole page, or at the end of the row for one item. Keep one prominent button per page.
- **Posters.** Show the poster without its name, except in search results. Mark how a title is getting on with one 24-point symbol in the top corner, and read its label to VoiceOver. A missing poster shows the name.
- **Title pages.** Run the picture to the top edge, behind the toolbar, and fade it into the page. Ask for choices such as seasons in a half-height sheet, once the person has decided to act.
- **Loading.** Show the shape of content that has not arrived, not a spinner. Build it from the pieces in `Skeletons.swift` and finish with `skeleton("Loading …")`, which greys it, pulses it and gives VoiceOver one label. Use about as many rows or tiles as usually arrive. Keep the small spinner for work the person started, such as a button that is sending, and for a refresh beside content that is already on screen.
- **Failure.** Use `RequestFailure` for a failed read. Do not put a card inside a card.
- **Dashboard tile.** Place the tinted symbol on the left and the tabular value on the right. Put the label and its detail below. Use a quiet wash of the symbol tint over the card surface.
- **Dashboard link.** Align a tinted symbol badge, a title and supporting line, and a quiet trailing chevron. Keep the row as one accessible target.
- **Activity feed.** Lead with the event's symbol tinted by status, then the title and detail. Put the status pill above the relative time. Rows have no tap action. Stack each row at accessibility text sizes.
- **Workflow action.** Put the work trigger in a compact button beside the current run status. Keep the external run link separate.
- **Status and feedback.** Pair the status pill with the item it describes. Keep the last good reading visible during refresh. Place Retry beside failures, and show the last successful read time for stale data.
- **Charts.** Keep metric sparklines next to their values.

## Checks

`check-design.sh` runs in CI and fails when a size, text style, corner, divider or colour bypasses these rules. Change the rule here before you change the script.
