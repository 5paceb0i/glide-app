# A/V sync test

Checks that system audio, the microphone and the webcam line up with the screen, in a recording and in an export.

```sh
B=build/Build/Products/Release
$B/glide-sync make out/sync.mp4      # white flash + 1 kHz beep every second, exactly aligned
```

Record in Glide (system audio / mic / webcam on) while playing `out/sync.mp4` in QuickTime Player, then:

```sh
$B/glide-sync analyze ~/Movies/Glide/<recording>.glide   # offsets of each audio track and the webcam vs the screen
$B/glide-sync analyze out/export.mp4                      # beeps vs flashes in an exported video
```

The measurement code is in `Sources/GlideCore/Analysis`.
