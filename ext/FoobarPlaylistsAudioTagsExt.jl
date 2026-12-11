module FoobarPlaylistsAudioTagsExt

using FoobarPlaylists
using AudioTags

function parse_rg_db(vals::Vector{String})::Float32
    isempty(vals) && return NaN32
    s = replace(strip(first(vals)), r"\s*dB$"i => "")
    v = tryparse(Float32, s)
    return isnothing(v) ? -1000.0f0 : v
end

function parse_rg_peak(vals::Vector{String})::Float32
    isempty(vals) && return NaN32
    v = tryparse(Float32, strip(first(vals)))
    return isnothing(v) ? -1.0f0 : v
end

function codec_from_ext(path::AbstractString)::String
    ext = lowercase(splitext(path)[2])
    return ext == ".flac" ? "FLAC" :
           ext == ".mp3"  ? "MP3"  :
           ext in (".m4a", ".mp4") ? "AAC" :
           ext == ".opus" ? "Opus" :
           ext == ".ogg"  ? "Vorbis" :
           ext == ".wav"  ? "PCM" :
           ext in (".aiff", ".aif", ".aifc") ? "AIFF" : ""
end

function FoobarPlaylists.FPLTrack(entry::AudioFileEntry; windows_paths::Bool = true)::FPLTrack
    isnothing(entry.tag) && error("Cannot convert AudioFileEntry with error: $(entry.error)")
    tag = entry.tag

    # Build primary metadata dictionary
    tags = Dict{String, Vector{String}}()
    !isnothing(tag.title)       && (tags["TITLE"] = [tag.title])
    !isnothing(tag.artist)      && (tags["ARTIST"] = [tag.artist])
    !isnothing(tag.album)       && (tags["ALBUM"] = [tag.album])
    !isnothing(tag.albumartist) && (tags["ALBUM ARTIST"] = [tag.albumartist])
    !isnothing(tag.year)        && (tags["DATE"] = [tag.year])
    !isnothing(tag.genre)       && (tags["GENRE"] = [tag.genre])
    !isnothing(tag.track)       && (tags["TRACKNUMBER"] = [string(tag.track)])
    !isnothing(tag.track_total) && (tags["TOTALTRACKS"] = [string(tag.track_total)])
    !isnothing(tag.disc)        && (tags["DISCNUMBER"] = [string(tag.disc)])
    !isnothing(tag.disc_total)  && (tags["TOTALDISCS"] = [string(tag.disc_total)])

    for (k, vals) in tag.extra
        uk = uppercase(strip(k))
        uk == "ALBUMARTIST" && (uk = "ALBUM ARTIST")
        haskey(tags, uk) || (tags[uk] = copy(vals))
    end

    # Extract ReplayGain fields if present in extra tags
    rg_tg = parse_rg_db(get(tag.extra, "REPLAYGAIN_TRACK_GAIN", String[]))
    rg_ag = parse_rg_db(get(tag.extra, "REPLAYGAIN_ALBUM_GAIN", String[]))
    rg_tp = parse_rg_peak(get(tag.extra, "REPLAYGAIN_TRACK_PEAK", String[]))
    rg_ap = parse_rg_peak(get(tag.extra, "REPLAYGAIN_ALBUM_PEAK", String[]))

    # Populate secondary technical info fields
    info = Dict{String, String}()
    tag.bitrate > 0    && (info["bitrate"] = string(round(Int, tag.bitrate)))
    tag.samplerate > 0 && (info["samplerate"] = string(tag.samplerate))
    tag.channels > 0   && (info["channels"] = string(tag.channels))
    codec = codec_from_ext(entry.path)
    !isempty(codec)    && (info["codec"] = codec)

    # Convert WSL path to Windows path + file:// URI if requested
    out_path = windows_paths ? wsl_to_windows_path(abspath(entry.path)) : abspath(entry.path)
    uri = startswith(out_path, "file://") ? out_path : "file://" * out_path

    # Stat file on disk for size & Windows FILETIME timestamp
    st = stat(entry.path)
    fsize = UInt64(max(0, st.size))
    tstamp = FoobarPlaylists.unix_to_filetime(st.mtime)

    return FPLTrack(
        uri = uri,
        path = out_path,
        filesize = fsize,
        timestamp = tstamp,
        duration = tag.duration,
        rg_track_gain = rg_tg,
        rg_album_gain = rg_ag,
        rg_track_peak = rg_tp,
        rg_album_peak = rg_ap,
        tags = tags,
        info = info
    )
end

function FoobarPlaylists.FPLPlaylist(entries::AbstractVector{AudioFileEntry}; windows_paths::Bool = true)::FPLPlaylist
    valid = filter(e -> isnothing(e.error) && !isnothing(e.tag), entries)
    tracks = [FPLTrack(e; windows_paths = windows_paths) for e in valid]
    return FPLPlaylist(tracks)
end

function FoobarPlaylists.write_fpl(filepath::AbstractString, entries::AbstractVector{AudioFileEntry}; windows_paths::Bool = true)
    pl = FPLPlaylist(entries; windows_paths = windows_paths)
    return write_fpl(filepath, pl)
end

end # module
