# Video Splitter

Linux desktop app that splits a video at a maximum file size. The video and audio are copied, not re-encoded, and each part keeps the source container (an `.mp4` stays a set of `.mp4` files).

## Run

Fetch the pinned MKVToolNix 104.0 AppImage and its source tarball:

```bash
./tool/fetch_mkvmerge.sh
```

Then:

```bash
flutter run -d linux
```

The fetch script downloads MKVToolNix and a static ffmpeg build. mkvmerge chooses the cut points. ffmpeg copies each part back into the original container. The Linux build puts both tools in the application bundle. You do not install them yourself, and running the app does not need FUSE. The build stops if `tool/fetch_mkvmerge.sh` has not been run.

## Size

The max size is in MB, where 1 MB is 1024 × 1024 bytes. That is the `m` unit mkvmerge uses for `--split size:`.

mkvmerge only cuts immediately before a keyframe, and it does that on the first keyframe after the limit is reached. A part can be slightly larger than the size you entered. The output folder defaults to the folder that contains the source video. Parts are named `<name>-001`, `<name>-002`, and so on, with the source extension.

## License notice

MKVToolNix is GPL v2 and the bundled ffmpeg build is GPL. `THIRD_PARTY_NOTICES` names the pinned versions. The fetch script downloads the matching source tarballs, and the Linux bundle includes those tarballs with the binaries.
