#!/usr/bin/env bash
# Downloads a pinned MKVToolNix AppImage and its matching source tarball.
set -euo pipefail

version="104.0"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dest="${root}/third_party/mkvtoolnix"
appimage="MKVToolNix_GUI-${version}-x86_64.AppImage"
source_tarball="mkvtoolnix-${version}.tar.xz"
appimage_url="https://mkvtoolnix.download/appimage/${appimage}"
source_url="https://mkvtoolnix.download/sources/${source_tarball}"
checksum_url="https://mkvtoolnix.download/sources/${source_tarball}.sha256"

mkdir -p "${dest}"

download() {
  local url="$1"
  local output="$2"
  if [[ -f "${output}" ]]; then
    return
  fi
  echo "Downloading ${url}"
  curl -fL --retry 3 --retry-delay 2 -o "${output}.partial" "${url}"
  mv "${output}.partial" "${output}"
}

download "${appimage_url}" "${dest}/${appimage}"
chmod u+rx "${dest}/${appimage}"

download "${source_url}" "${dest}/${source_tarball}"
curl -fL --retry 3 --retry-delay 2 -o "${dest}/${source_tarball}.sha256" "${checksum_url}"

if ! (cd "${dest}" && sha256sum -c "${source_tarball}.sha256"); then
  rm -f "${dest}/${source_tarball}"
  echo "Checksum failed for ${source_tarball}" >&2
  exit 1
fi

# The AppImage runtime's extract-and-run mode writes a file listing to stdout
# and corrupts mkvmerge's progress lines. Extract once here and ship the
# mkvmerge binary plus its libraries. Running that binary does not need FUSE.
if [[ ! -x "${dest}/squashfs-root/usr/bin/mkvmerge" ]]; then
  rm -rf "${dest}/squashfs-root"
  (cd "${dest}" && "./${appimage}" --appimage-extract >/dev/null)
fi

echo "mkvmerge ${version} is in ${dest}"

# mkvmerge writes Matroska only. A static ffmpeg copies each part back into
# the source container without re-encoding.
ffmpeg_dest="${root}/third_party/ffmpeg"
ffmpeg_archive="ffmpeg-release-amd64-static.tar.xz"
ffmpeg_url="https://johnvansickle.com/ffmpeg/releases/${ffmpeg_archive}"
ffmpeg_md5="7fa72b652e19bf84c9461e332ea1cdf3"

mkdir -p "${ffmpeg_dest}"
download "${ffmpeg_url}" "${ffmpeg_dest}/${ffmpeg_archive}"
printf '%s  %s\n' "${ffmpeg_md5}" "${ffmpeg_archive}" > "${ffmpeg_dest}/${ffmpeg_archive}.md5"
if ! (cd "${ffmpeg_dest}" && md5sum -c "${ffmpeg_archive}.md5"); then
  rm -f "${ffmpeg_dest}/${ffmpeg_archive}"
  echo "Checksum failed for ${ffmpeg_archive}" >&2
  exit 1
fi

if [[ ! -x "${ffmpeg_dest}/ffmpeg" ]]; then
  tar -xJf "${ffmpeg_dest}/${ffmpeg_archive}" -C "${ffmpeg_dest}" --wildcards '*/ffmpeg' '*/ffprobe' '*/GPLv3.txt'
  extracted="$(find "${ffmpeg_dest}" -mindepth 2 -maxdepth 2 -type f -name ffmpeg -print -quit)"
  cp "${extracted}" "${ffmpeg_dest}/ffmpeg"
  license="$(find "${ffmpeg_dest}" -mindepth 2 -maxdepth 2 -type f -name GPLv3.txt -print -quit)"
  if [[ -n "${license}" ]]; then
    cp "${license}" "${ffmpeg_dest}/GPLv3.txt"
  fi
  chmod u+rx "${ffmpeg_dest}/ffmpeg"
fi

ffmpeg_release="$("${ffmpeg_dest}/ffmpeg" -version | awk 'NR==1 { print $3 }')"
ffmpeg_release="${ffmpeg_release%-static}"
ffmpeg_source="ffmpeg-${ffmpeg_release}.tar.xz"
download "https://ffmpeg.org/releases/${ffmpeg_source}" "${ffmpeg_dest}/${ffmpeg_source}"

echo "ffmpeg ${ffmpeg_release} is in ${ffmpeg_dest}"
