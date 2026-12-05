# KM — Android TV remote validation

This checklist is for a real Android TV / Google TV device or emulator. It validates DPAD focus and activation with the same key events sent by a standard remote.

## Connect ADB

1. Enable Developer options and Network debugging / USB debugging on the TV.
2. Connect from the computer:
   ```bash
   adb connect TV_IP_ADDRESS:5555
   adb devices
   ```
3. Open KM manually on the TV. Keep the app in the foreground for the tests below.

## Remote key commands

Run one command at a time. These simulate the physical remote:

```bash
# Up / Down / Left / Right
adb shell input keyevent KEYCODE_DPAD_UP
adb shell input keyevent KEYCODE_DPAD_DOWN
adb shell input keyevent KEYCODE_DPAD_LEFT
adb shell input keyevent KEYCODE_DPAD_RIGHT

# OK / Select and Back
adb shell input keyevent KEYCODE_DPAD_CENTER
adb shell input keyevent KEYCODE_ENTER
adb shell input keyevent KEYCODE_BACK
```

## Navigation acceptance checklist

- [ ] On launch, the active tab has a visible focus outline.
- [ ] Left / Right moves between Início, Pesquisa, Favoritos and TV.
- [ ] Down from the tab bar enters the page content; Up returns to the tab bar.
- [ ] Início: move through every horizontal carousel in both directions; no card or row traps focus.
- [ ] Open a music item with OK; playback starts and focus remains visible.
- [ ] In the player, OK reveals controls; directional keys can reach every control; OK activates it.
- [ ] Back from an expanded video returns to the same player position and screen.
- [ ] Back from the player returns to the previous page / list rather than unexpectedly exiting the app.
- [ ] Pesquisa: focus the search field, open the TV keyboard with OK, type a query, then move through results and open one.
- [ ] Favoritos: move through all saved items, open one, and return to the same area.
- [ ] TV: move through channel groups, select a channel, open / close the guide and return to the channel list.
- [ ] Settings can be reached and closed with the remote.
- [ ] No button is reachable only by touch or mouse; all important actions can be activated with OK.
- [ ] Focus never disappears off-screen; scrolling follows the focused item.

## Audio / video buffering checks

Start a clean log capture before testing playback:

```bash
adb logcat -c
adb logcat -v time | grep -iE "ExoPlayer|LoadError|PlaybackException|NewPipe|buffering|HTTP"
```

In a second terminal, test a song from search, then another from a chart/list. For each one:
- [ ] Audio starts without opening an external YouTube page.
- [ ] Let it play for at least 3 minutes; note any repeated buffering.
- [ ] Switch audio to its official video and back; playback resumes near the same position.
- [ ] Skip to the next track; the next audio starts and does not reuse an expired prefetch URL.
- [ ] Repeat once on a weaker Wi-Fi connection if possible.

To save the captured log for diagnosis:

```bash
adb logcat -d -v time > km-playback-log.txt
```

Logs can contain device information. Review the file before sharing it.

## Record a failure

If a step fails, note the screen, the focused item before pressing the key, the key pressed, and what happened. For playback, also note the track, whether audio or video was selected, and whether buffering happened at startup or during playback. A short phone video of the TV is useful. Do not treat successful ADB key injection alone as proof that the visual focus/navigation is correct: verify the focus outline and the resulting screen on the TV.

## Limits

ADB can inject remote key events and help reproduce navigation. It cannot certify the visual layout, focus visibility, remote repeat behaviour, or manufacturer-specific key mapping without a real-device run.
