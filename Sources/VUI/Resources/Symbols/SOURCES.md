# Portable Symbol Sources

The SVG assets in this directory are derived from the official
[Material Design Icons](https://github.com/google/material-design-icons)
repository. The table lists each source path relative to the
`material-design-icons/` checkout. See the [notice](NOTICE) and
[Apache 2.0 license](LICENSE-APACHE-2.0.txt).

## Naming and variant rules

- Resource names prefer established system-symbol names when a semantically
  matching glyph exists, and otherwise use neutral, dot-separated names.
- Resource names can omit words such as `key` from the Material source name.
- A regular symbol normally uses `materialiconsoutlined` and its `.fill` variant
  uses `materialicons`.
- A `.fill` variant is included only when it has meaningfully different visible
  geometry. Linear action symbols remain single resources.
- State names such as `.off`, `.open`, `.low`, `.charging`, and `.alert`
  describe semantic states rather than fill variants.
- Duplicate aliases are not bundled. For example, the trash-can pair is
  exposed as `trash` and `trash.fill`, not as an additional `delete` pair.
- When the ordinary outlined style does not produce distinct regular geometry,
  an explicit alternate source icon is selected and recorded below.

## Source files

| Bundled resource | Canonical Material source |
| --- | --- |
| `add.svg` | `material-design-icons/src/content/add/materialicons/24px.svg` |
| `arrow.left.svg` | `material-design-icons/src/navigation/arrow_back/materialicons/24px.svg` |
| `arrow.right.svg` | `material-design-icons/src/navigation/arrow_forward/materialicons/24px.svg` |
| `arrowtriangle.down.fill.svg` | `material-design-icons/symbols/web/arrow_drop_down/materialsymbolsoutlined/arrow_drop_down_24px.svg` |
| `arrowtriangle.left.fill.svg` | `material-design-icons/symbols/web/arrow_left/materialsymbolsoutlined/arrow_left_24px.svg` |
| `arrowtriangle.right.fill.svg` | `material-design-icons/symbols/web/arrow_right/materialsymbolsoutlined/arrow_right_24px.svg` |
| `arrowtriangle.up.fill.svg` | `material-design-icons/symbols/web/arrow_drop_up/materialsymbolsoutlined/arrow_drop_up_24px.svg` |
| `battery.alert.svg` | `material-design-icons/src/device/battery_alert/materialicons/24px.svg` |
| `battery.charging.svg` | `material-design-icons/src/device/battery_charging_full/materialicons/24px.svg` |
| `battery.full.svg` | `material-design-icons/src/device/battery_full/materialicons/24px.svg` |
| `battery.low.svg` | `material-design-icons/src/device/battery_1_bar/materialicons/24px.svg` |
| `bell.svg` | `material-design-icons/src/social/notifications/materialiconsoutlined/24px.svg` |
| `bell.fill.svg` | `material-design-icons/src/social/notifications/materialicons/24px.svg` |
| `check.svg` | `material-design-icons/src/navigation/check/materialicons/24px.svg` |
| `checkmark.square.svg` | `material-design-icons/symbols/web/check_box/materialsymbolsoutlined/check_box_24px.svg` |
| `chevron.down.svg` | `material-design-icons/src/navigation/expand_more/materialicons/24px.svg` |
| `chevron.left.svg` | `material-design-icons/src/navigation/chevron_left/materialicons/24px.svg` |
| `chevron.right.svg` | `material-design-icons/src/navigation/chevron_right/materialicons/24px.svg` |
| `chevron.up.svg` | `material-design-icons/src/navigation/expand_less/materialicons/24px.svg` |
| `close.svg` | `material-design-icons/src/navigation/close/materialicons/24px.svg` |
| `cloud.svg` | `material-design-icons/src/file/cloud/materialiconsoutlined/24px.svg` |
| `cloud.fill.svg` | `material-design-icons/src/file/cloud/materialicons/24px.svg` |
| `copy.svg` | `material-design-icons/src/content/content_copy/materialicons/24px.svg` |
| `download.svg` | `material-design-icons/src/file/download/materialicons/24px.svg` |
| `draw.svg` | `material-design-icons/src/editor/draw/materialicons/24px.svg` |
| `edit.svg` | `material-design-icons/src/image/edit/materialicons/24px.svg` |
| `error.svg` | `material-design-icons/src/alert/error_outline/materialicons/24px.svg` |
| `error.fill.svg` | `material-design-icons/src/alert/error/materialicons/24px.svg` |
| `file.svg` | `material-design-icons/src/editor/insert_drive_file/materialiconsoutlined/24px.svg` |
| `file.fill.svg` | `material-design-icons/src/editor/insert_drive_file/materialicons/24px.svg` |
| `filter.svg` | `material-design-icons/src/content/filter_list/materialicons/24px.svg` |
| `folder.svg` | `material-design-icons/src/file/folder/materialiconsoutlined/24px.svg` |
| `folder.fill.svg` | `material-design-icons/src/file/folder/materialicons/24px.svg` |
| `folder.open.svg` | `material-design-icons/src/file/folder_open/materialiconsoutlined/24px.svg` |
| `heart.svg` | `material-design-icons/src/action/favorite_border/materialicons/24px.svg` |
| `heart.fill.svg` | `material-design-icons/src/action/favorite/materialicons/24px.svg` |
| `help.svg` | `material-design-icons/src/action/help_outline/materialicons/24px.svg` |
| `help.fill.svg` | `material-design-icons/src/action/help/materialicons/24px.svg` |
| `home.svg` | `material-design-icons/src/action/home/materialiconsoutlined/24px.svg` |
| `home.fill.svg` | `material-design-icons/src/action/home/materialicons/24px.svg` |
| `info.svg` | `material-design-icons/src/action/info/materialiconsoutlined/24px.svg` |
| `info.fill.svg` | `material-design-icons/src/action/info/materialicons/24px.svg` |
| `keyboard.command.svg` | `material-design-icons/symbols/web/keyboard_command_key/materialsymbolsoutlined/keyboard_command_key_24px.svg` |
| `keyboard.control.svg` | `material-design-icons/symbols/web/keyboard_control_key/materialsymbolsoutlined/keyboard_control_key_24px.svg` |
| `keyboard.option.svg` | `material-design-icons/symbols/web/keyboard_option_key/materialsymbolsoutlined/keyboard_option_key_24px.svg` |
| `keyboard.shift.svg` | `material-design-icons/symbols/web/shift/materialsymbolsoutlined/shift_24px.svg` |
| `lock.svg` | `material-design-icons/src/action/lock/materialiconsoutlined/24px.svg` |
| `lock.fill.svg` | `material-design-icons/src/action/lock/materialicons/24px.svg` |
| `lock.open.svg` | `material-design-icons/src/action/lock_open/materialiconsoutlined/24px.svg` |
| `lock.open.fill.svg` | `material-design-icons/src/action/lock_open/materialicons/24px.svg` |
| `menu.svg` | `material-design-icons/src/navigation/menu/materialicons/24px.svg` |
| `minus.square.svg` | `material-design-icons/symbols/web/indeterminate_check_box/materialsymbolsoutlined/indeterminate_check_box_24px.svg` |
| `more.horizontal.svg` | `material-design-icons/src/navigation/more_horiz/materialicons/24px.svg` |
| `more.vertical.svg` | `material-design-icons/src/navigation/more_vert/materialicons/24px.svg` |
| `pause.svg` | `material-design-icons/src/av/pause/materialicons/24px.svg` |
| `person.svg` | `material-design-icons/src/social/person/materialiconsoutlined/24px.svg` |
| `person.fill.svg` | `material-design-icons/src/social/person/materialicons/24px.svg` |
| `photo.svg` | `material-design-icons/src/image/photo/materialiconsoutlined/24px.svg` |
| `photo.fill.svg` | `material-design-icons/src/editor/insert_photo/materialiconstwotone/24px.svg` |
| `play.svg` | `material-design-icons/src/av/play_arrow/materialicons/24px.svg` |
| `recycle.svg` | `material-design-icons/src/social/recycling/materialicons/24px.svg` |
| `refresh.svg` | `material-design-icons/src/navigation/refresh/materialicons/24px.svg` |
| `remove.svg` | `material-design-icons/src/content/remove/materialicons/24px.svg` |
| `save.svg` | `material-design-icons/src/content/save/materialicons/24px.svg` |
| `search.svg` | `material-design-icons/src/action/search/materialicons/24px.svg` |
| `settings.svg` | `material-design-icons/src/action/settings/materialiconsoutlined/24px.svg` |
| `settings.fill.svg` | `material-design-icons/src/action/settings/materialicons/24px.svg` |
| `share.svg` | `material-design-icons/src/social/share/materialicons/24px.svg` |
| `sort.svg` | `material-design-icons/src/content/sort/materialicons/24px.svg` |
| `square.svg` | `material-design-icons/symbols/web/check_box_outline_blank/materialsymbolsoutlined/check_box_outline_blank_24px.svg` |
| `star.svg` | `material-design-icons/src/toggle/star_border/materialicons/24px.svg` |
| `star.fill.svg` | `material-design-icons/src/toggle/star/materialicons/24px.svg` |
| `stop.svg` | `material-design-icons/src/av/stop/materialicons/24px.svg` |
| `text.document.svg` | `material-design-icons/src/action/description/materialiconsoutlined/24px.svg` |
| `trash.svg` | `material-design-icons/src/action/delete/materialiconsoutlined/24px.svg` |
| `trash.fill.svg` | `material-design-icons/src/action/delete/materialicons/24px.svg` |
| `upload.svg` | `material-design-icons/src/file/upload/materialicons/24px.svg` |
| `visibility.svg` | `material-design-icons/src/action/visibility/materialiconsoutlined/24px.svg` |
| `visibility.fill.svg` | `material-design-icons/src/action/visibility/materialicons/24px.svg` |
| `visibility.off.svg` | `material-design-icons/src/action/visibility_off/materialiconsoutlined/24px.svg` |
| `visibility.off.fill.svg` | `material-design-icons/src/action/visibility_off/materialicons/24px.svg` |
| `volume.svg` | `material-design-icons/src/av/volume_up/materialicons/24px.svg` |
| `volume.off.svg` | `material-design-icons/src/av/volume_off/materialicons/24px.svg` |
| `warning.svg` | `material-design-icons/src/alert/warning_amber/materialiconsoutlined/24px.svg` |
| `warning.fill.svg` | `material-design-icons/src/alert/warning/materialicons/24px.svg` |
| `wifi.svg` | `material-design-icons/src/notification/wifi/materialicons/24px.svg` |
| `wifi.off.svg` | `material-design-icons/src/notification/wifi_off/materialicons/24px.svg` |

## Modifications

SwiftVVD removed the transparent background rectangle from [draw.svg](draw.svg)
and split the original path into the pencil and its stroke so that symbol
effects can animate them independently. Both paths use the original coordinates.

## Layer metadata

Files named `*.layers.json` are runtime layer and effect metadata. They do not
record asset provenance or regular-to-fill aliases. Human-readable source
selection and rename decisions belong in this document.
