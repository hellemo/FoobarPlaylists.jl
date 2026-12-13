module FoobarPlaylistsAudioTagsExt

using FoobarPlaylists
using FoobarPlaylists: RG_GAIN_UNSET, RG_PEAK_UNSET, unix_to_filetime
using AudioTags

# ReplayGain values: a missing value, an empty list or an unparsable string is "unset".
parse_rg_gain(::Nothing) = RG_GAIN_UNSET
function parse_rg_gain(vals::AbstractVector{<:AbstractString})
    isempty(vals) && return RG_GAIN_UNSET
    s = replace(strip(first(vals)), r"\s*dB$"i => "")
    return something(tryparse(Float32, s), RG_GAIN_UNSET)
end

parse_rg_peak(::Nothing) = RG_PEAK_UNSET
function parse_rg_peak(vals::AbstractVector{<:AbstractString})
    isempty(vals) && return RG_PEAK_UNSET
    return something(tryparse(Float32, strip(first(vals))), RG_PEAK_UNSET)
end

const CODECS = Dict(
    ".flac" => "FLAC", ".mp3" => "MP3", ".m4a" => "AAC", ".mp4" => "AAC",
    ".opus" => "Opus", ".ogg" => "Vorbis", ".wav" => "PCM",
    ".aiff" => "AIFF", ".aif" => "AIFF", ".aifc" => "AIFF",
)
codec_from_ext(path::AbstractString) = get(CODECS, lowercase(splitext(path)[2]), "")

set_tag!(tags, key, ::Nothing) = tags
set_tag!(tags, key, value) = (tags[key] = [string(value)]; tags)

function FoobarPlaylists.FPLTrack(entry::AudioFileEntry; windows_paths::Bool = true)
    tag = entry.tag
    isnothing(tag) && throw(ArgumentError("cannot convert $(entry.path) to FPLTrack: $(entry.error)"))

    # Primary metadata
    tags = FieldDict{Vector{String}}()
    set_tag!(tags, "TITLE", tag.title)
    set_tag!(tags, "ARTIST", tag.artist)
    set_tag!(tags, "ALBUM", tag.album)
    set_tag!(tags, "ALBUM ARTIST", tag.albumartist)
    set_tag!(tags, "DATE", tag.year)
    set_tag!(tags, "GENRE", tag.genre)
    set_tag!(tags, "TRACKNUMBER", tag.track)
    set_tag!(tags, "TOTALTRACKS", tag.track_total)
    set_tag!(tags, "DISCNUMBER", tag.disc)
    set_tag!(tags, "TOTALDISCS", tag.disc_total)

    # Extra tags keep their original case; FieldDict lookups ignore case
    for (k, vals) in tag.extra
        key = String(strip(k))
        FoobarPlaylists.ci_isequal(key, "ALBUMARTIST") && (key = "ALBUM ARTIST")
        haskey(tags, key) || (tags[key] = String[v for v in vals])
    end

    # Secondary technical info
    info = FieldDict{String}()
    tag.bitrate > 0 && (info["bitrate"] = string(round(Int, tag.bitrate)))
    tag.samplerate > 0 && (info["samplerate"] = string(tag.samplerate))
    tag.channels > 0 && (info["channels"] = string(tag.channels))
    codec = codec_from_ext(entry.path)
    isempty(codec) || (info["codec"] = codec)

    # Convert WSL path to Windows path + file:// URI if requested
    abs_path = abspath(entry.path)
    out_path = windows_paths ? wsl_to_windows_path(abs_path) : abs_path

    # File size and Windows FILETIME timestamp
    st = stat(entry.path)

    return FPLTrack(
        uri = "file://" * out_path,
        path = out_path,
        filesize = UInt64(max(0, st.size)),
        timestamp = unix_to_filetime(st.mtime),
        duration = tag.duration,
        rg_track_gain = parse_rg_gain(get(tags, "REPLAYGAIN_TRACK_GAIN", nothing)),
        rg_album_gain = parse_rg_gain(get(tags, "REPLAYGAIN_ALBUM_GAIN", nothing)),
        rg_track_peak = parse_rg_peak(get(tags, "REPLAYGAIN_TRACK_PEAK", nothing)),
        rg_album_peak = parse_rg_peak(get(tags, "REPLAYGAIN_ALBUM_PEAK", nothing)),
        tags = tags,
        info = info,
    )
end

"""
    FPLPlaylist(entries::AbstractVector{<:AudioFileEntry}; windows_paths = true)

Build a playlist from `AudioTags.scan_tags` results. Entries that failed to scan
(non-`nothing` `error` or missing `tag`) are skipped.
"""
function FoobarPlaylists.FPLPlaylist(entries::AbstractVector{<:AudioFileEntry}; windows_paths::Bool = true)
    tracks = [FPLTrack(e; windows_paths) for e in entries if isnothing(e.error) && !isnothing(e.tag)]
    return FPLPlaylist(tracks)
end

function FoobarPlaylists.write_fpl(dest::Union{IO, AbstractString}, entries::AbstractVector{<:AudioFileEntry};
                                   windows_paths::Bool = true)
    return write_fpl(dest, FPLPlaylist(entries; windows_paths))
end

end # module
