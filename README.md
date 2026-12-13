# FoobarPlaylists.jl

[![CI](https://github.com/hellemo/FoobarPlaylists.jl/actions/workflows/CI.yml/badge.svg)](https://github.com/hellemo/FoobarPlaylists.jl/actions/workflows/CI.yml)

A fast, **zero-dependency, pure-Julia** library for reading and writing **foobar2000 binary `.fpl` playlists**, including deduplicated UTF-8 string pools, cached metadata tags, ReplayGain values, technical stream info, and Windows ↔ WSL path helpers.

## Features

* **Zero runtime dependencies:** 100% pure Julia using only `Base`.
* **Fast binary `.fpl` parsing (`read_fpl`):** Reads foobar2000 `.fpl` playlists (including multi-value tags, subsong indices, file sizes, Windows `FILETIME` timestamps, durations, ReplayGain gains/peaks, and cached codec/bitrate/samplerate info).
* **Valid `.fpl` generation (`write_fpl`):** Serializes `FPLPlaylist` objects with deduplicated UTF-8 string pools and indexed metadata dictionaries that open natively in foobar2000 without re-scanning.
* **Windows ↔ WSL path translation:** Built-in `wsl_to_windows_path` and `windows_to_wsl_path` helpers for seamless cross-environment workflows.
* **Optional `AudioTags.jl` extension (`FoobarPlaylistsAudioTagsExt`):** Convert `AudioTags.scan_tags` results directly into `.fpl` playlists when `AudioTags` is loaded.

## Installation

```julia
using Pkg
Pkg.add(url="https://github.com/hellemo/FoobarPlaylists.jl")
```

## Quick Start

### Reading an Existing `.fpl` Playlist

```julia
using FoobarPlaylists

pl = read_fpl("milonga-social.fpl")

println("Tracks: ", length(pl))
println("First track: ", pl[1].path)
println("Duration: ", pl[1].duration, " s")
println("Tags: ", pl[1].tags)
println("Stream info: ", pl[1].info)

# Convert a Windows path stored in the playlist to a WSL path
wsl_path = windows_to_wsl_path(pl[1].path)
```

### Creating a New `.fpl` Playlist from Scratch

```julia
using FoobarPlaylists

tracks = [
    FPLTrack(
        uri = "file://C:\\Music\\Tango\\01.flac",
        path = "C:\\Music\\Tango\\01.flac",
        duration = 185.2,
        tags = Dict("TITLE" => ["La Cumparsita"], "ARTIST" => ["Juan D'Arienzo"]),
        info = Dict("codec" => "FLAC", "samplerate" => "44100", "channels" => "2")
    )
]

write_fpl("tango.fpl", FPLPlaylist(tracks))
```

### Generating `.fpl` Playlists Directly from `AudioTags.scan_tags`

When `AudioTags.jl` is also loaded, `FoobarPlaylistsAudioTagsExt` activates automatically so you can scan a directory on WSL or Windows and export a ready-to-open `.fpl` playlist with cached metadata and ReplayGain values:

```julia
using AudioTags
using FoobarPlaylists

entries = scan_tags("/mnt/c/Users/me/Music/Album")
sort!(entries; by = e -> (something(e.tag.disc, 1), something(e.tag.track, 0), e.path))

# Automatically translates `/mnt/c/...` paths to `file://C:\...` URIs
write_fpl("/mnt/c/Users/me/Desktop/album.fpl", entries)
```

## API Reference

* `FPLTrack(; uri, path, ...)`: One playlist entry. `tags` and `info` are `FieldDict`s; unset ReplayGain values are `-1000` (gain) / `-1` (peak).
* `FieldDict{V}`: An `AbstractDict{String,V}` whose keys keep their original case (as stored by foobar2000) but are looked up case-insensitively, so `t.tags["TITLE"]` finds a field stored as `title`.
* `FPLPlaylist(tracks)`: An `AbstractVector{FPLTrack}`.
* `read_fpl(path_or_io) -> FPLPlaylist`: Parse a foobar2000 binary `.fpl` file or `IO` stream (from its current position).
* `write_fpl(path_or_io, playlist::FPLPlaylist)`: Serialize an `FPLPlaylist` into a foobar2000 `.fpl` file or `IO`. Writing to a path is atomic.
* `write_fpl(path_or_io, entries::AbstractVector{<:AudioFileEntry}; windows_paths=true)`: *(Requires `AudioTags`)* Convert scanned audio files directly into an `.fpl` playlist.
* `FPLPlaylist(entries::AbstractVector{<:AudioFileEntry}; windows_paths=true)`: *(Requires `AudioTags`)* Build the playlist without writing it.
* `wsl_to_windows_path(path) -> String`: Convert `/mnt/c/...` paths to `C:\...`; other paths are returned unchanged.
* `windows_to_wsl_path(path) -> String`: Convert `C:\...` (or `C:/...`) paths to `/mnt/c/...`; other paths, including UNC paths, are returned unchanged.

## Development

Tests use [TestItems.jl](https://github.com/julia-vscode/TestItems.jl). `AudioTags` is unregistered, and its repository uses SHA-256 git objects that Pkg cannot clone, so set up the test environment once with a local checkout:

```sh
git clone https://github.com/hellemo/AudioTags.jl ../AudioTags.jl
julia --project=test -e 'using Pkg; Pkg.develop([PackageSpec(path="."), PackageSpec(path="../AudioTags.jl")])'
julia --project=test test/runtests.jl
```
# FoobarPlaylists.jl
