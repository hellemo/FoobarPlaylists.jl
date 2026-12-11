module FoobarPlaylists

export FPLTrack, FPLPlaylist, read_fpl, write_fpl, wsl_to_windows_path, windows_to_wsl_path

# Convert WSL path "/mnt/c/Users/..." -> "C:\\Users\\..."
function wsl_to_windows_path(path::AbstractString)::String
    m = match(r"^/mnt/([a-zA-Z])/(.*)$", path)
    isnothing(m) && return String(path)
    drive = uppercase(m.captures[1])
    rest = replace(m.captures[2], '/' => '\\')
    return "$(drive):\\$(rest)"
end

# Convert Windows path "C:\\Users\\..." -> "/mnt/c/Users/..."
function windows_to_wsl_path(path::AbstractString)::String
    m = match(r"^([a-zA-Z]):\\(.*)$", path)
    isnothing(m) && return String(path)
    drive = lowercase(m.captures[1])
    rest = replace(m.captures[2], '\\' => '/')
    return "/mnt/$(drive)/$(rest)"
end

# Convert Unix epoch seconds to Windows FILETIME (100-ns ticks since Jan 1, 1601)
function unix_to_filetime(unix_sec::Real)::UInt64
    unix_sec <= 0 && return UInt64(0)
    return UInt64(round(Int64, (unix_sec + 11644473600.0) * 10_000_000))
end

const FPL_MAGIC = UInt8[
    0xe1, 0xa0, 0x9c, 0x91, 0xf8, 0x3c, 0x77, 0x42,
    0x85, 0x2c, 0x3b, 0xcc, 0x14, 0x01, 0xd3, 0xf2
]

# Sentinels foobar2000 uses for "no ReplayGain value"
const RG_GAIN_UNSET = -1000.0f0
const RG_PEAK_UNSET = -1.0f0

unset_if_nan(x::Real, sentinel::Float32) = (y = Float32(x); ifelse(isnan(y), sentinel, y))

is_upper_key(k::AbstractString) = !any(islowercase, k)
is_lower_key(k::AbstractString) = !any(isuppercase, k)

# Tag keys are case-insensitive in foobar2000 and stored upper-case; values of keys
# differing only in case are merged.
function normalize_tags(tags::AbstractDict)
    tags isa Dict{String, Vector{String}} && all(is_upper_key, keys(tags)) && return tags
    out = Dict{String, Vector{String}}()
    for (k, vals) in tags
        append!(get!(Vector{String}, out, uppercase(k)), vals)
    end
    return out
end

# Technical info keys are stored lower-case; case-insensitive duplicates are ambiguous.
function normalize_info(info::AbstractDict)
    info isa Dict{String, String} && all(is_lower_key, keys(info)) && return info
    out = Dict{String, String}()
    for (k, v) in info
        lk = lowercase(k)
        haskey(out, lk) && throw(ArgumentError("duplicate info key $(repr(lk)) (info keys are case-insensitive)"))
        out[lk] = v
    end
    return out
end

"""
    FPLTrack(; uri, path, subsong=0, filesize=0, timestamp=0, duration=0.0,
               rg_track_gain, rg_album_gain, rg_track_peak, rg_album_peak,
               tags=Dict(), info=Dict())

One playlist entry. Tag keys are normalised to upper case (values of keys that differ
only in case are merged) and info keys to lower case (case-insensitive duplicates throw
an `ArgumentError`). Missing ReplayGain values are `$(RG_GAIN_UNSET)` (gain) and
`$(RG_PEAK_UNSET)` (peak); `NaN` is converted to these sentinels.
"""
Base.@kwdef struct FPLTrack
    uri::String
    path::String
    subsong::UInt32 = 0
    filesize::UInt64 = 0
    timestamp::UInt64 = 0
    duration::Float64 = 0.0
    rg_track_gain::Float32 = RG_GAIN_UNSET
    rg_album_gain::Float32 = RG_GAIN_UNSET
    rg_track_peak::Float32 = RG_PEAK_UNSET
    rg_album_peak::Float32 = RG_PEAK_UNSET
    tags::Dict{String, Vector{String}} = Dict{String, Vector{String}}()
    info::Dict{String, String} = Dict{String, String}()

    function FPLTrack(uri, path, subsong, filesize, timestamp, duration,
                      rg_track_gain, rg_album_gain, rg_track_peak, rg_album_peak, tags, info)
        return new(uri, path, subsong, filesize, timestamp, duration,
                   unset_if_nan(rg_track_gain, RG_GAIN_UNSET),
                   unset_if_nan(rg_album_gain, RG_GAIN_UNSET),
                   unset_if_nan(rg_track_peak, RG_PEAK_UNSET),
                   unset_if_nan(rg_album_peak, RG_PEAK_UNSET),
                   normalize_tags(tags), normalize_info(info))
    end
end


struct FPLPlaylist
    tracks::Vector{FPLTrack}
end

Base.length(pl::FPLPlaylist) = length(pl.tracks)
Base.getindex(pl::FPLPlaylist, i) = pl.tracks[i]
Base.iterate(pl::FPLPlaylist, state...) = iterate(pl.tracks, state...)

function first_tag(t::FPLTrack, key::AbstractString)
    vals = get(t.tags, key, nothing)
    return isnothing(vals) || isempty(vals) ? nothing : first(vals)
end

function Base.show(io::IO, pl::FPLPlaylist)
    total_sec = sum(t.duration for t in pl.tracks; init = 0.0)
    mins = round(Int, total_sec / 60)
    print(io, "FPLPlaylist($(length(pl.tracks)) tracks, $(mins) min)")
end

function Base.show(io::IO, ::MIME"text/plain", pl::FPLPlaylist)
    total_sec = sum(t.duration for t in pl.tracks; init = 0.0)
    mins = round(Int, total_sec / 60)
    println(io, "FPLPlaylist ($(length(pl.tracks)) tracks, $(mins) min):")
    for (i, t) in enumerate(first(pl.tracks, 10))
        title = something(first_tag(t, "TITLE"), last(split(t.path, ('/', '\\'))))
        artist = something(first_tag(t, "ARTIST"), "")
        label = isempty(artist) ? title : "$artist — $title"
        println(io, "  ", lpad(i, 3), ". ", label)
    end
    length(pl.tracks) > 10 && println(io, "  ... ($(length(pl.tracks) - 10) more tracks)")
end

function pool_string(pool::Vector{UInt8}, offset::UInt32)::String
    start_idx = Int(offset) + 1
    (start_idx < 1 || start_idx > length(pool)) && return ""
    nul_idx = findnext(==(0x00), pool, start_idx)
    end_idx = isnothing(nul_idx) ? length(pool) : nul_idx - 1
    return String(copy(@view pool[start_idx:end_idx]))
end

uri_to_path(uri::String)::String = startswith(uri, "file://") ? uri[8:end] : uri

"""
    read_fpl(path_or_io) -> FPLPlaylist

Parse a foobar2000 binary `.fpl` playlist file or `IO` stream.
"""
function read_fpl(io::IO)::FPLPlaylist
    seekstart(io)
    magic = read(io, 16)
    magic == FPL_MAGIC || error("Not a valid foobar2000 .fpl playlist (invalid magic header)")

    pool_size = ltoh(read(io, UInt32))
    pool = read(io, pool_size)
    length(pool) == pool_size || error("Truncated .fpl string pool")

    track_count = ltoh(read(io, UInt32))
    tracks = FPLTrack[]
    sizehint!(tracks, track_count)

    key_dict = Dict{UInt32, String}()

    for _ in 1:track_count
        flags = ltoh(read(io, UInt32))
        uri_offset = ltoh(read(io, UInt32))
        uri = pool_string(pool, uri_offset)
        path = uri_to_path(uri)

        subsong = ltoh(read(io, UInt32))
        fsize = ltoh(read(io, UInt64))
        tstamp = ltoh(read(io, UInt64))
        duration = ltoh(read(io, Float64))

        rg_tg = ltoh(read(io, Float32))
        rg_ag = ltoh(read(io, Float32))
        rg_tp = ltoh(read(io, Float32))
        rg_ap = ltoh(read(io, Float32))

        tags = Dict{String, Vector{String}}()
        info = Dict{String, String}()

        if (flags & 0x01) != 0
            mh = Int(ltoh(read(io, UInt32)))
            meta_words = [ltoh(read(io, UInt32)) for _ in 1:mh]

            np = Int(meta_words[1])
            ns = Int(meta_words[2])

            # Layout inside `meta_words[3:end]`:
            # - Key definitions: pairs `(k_off, k_id)` at the front
            # - Primary values: `np` words right before the secondary pairs
            # - Secondary info: trailing `2 * ns` words `(ik_off, iv_off)`
            sec_start = mh - 2 * ns + 1
            val_start = sec_start - np

            # 1. Update persistent key dictionary from `(k_off, k_id)` pairs in `3:(val_start - 1)`
            i = 3
            while i + 1 <= val_start - 1
                k_off = meta_words[i]
                k_id = meta_words[i + 1]
                k_str = uppercase(pool_string(pool, k_off))
                !isempty(k_str) && (key_dict[k_id] = k_str)
                i += 2
            end

            # 2. Extract `np` primary tag values (slots 1..np map to key_dict[1..np], with fallback to previous key for multi-value tags)
            last_key = ""
            for idx in 1:np
                v_off = meta_words[val_start + idx - 1]
                val = pool_string(pool, v_off)
                key = get(key_dict, UInt32(idx), get(key_dict, UInt32(idx - 1), last_key))
                if !isempty(key)
                    last_key = key
                    push!(get!(tags, key, String[]), val)
                end
            end

            # 3. Extract `ns` secondary technical info pairs
            for s in 0:(ns - 1)
                ik_off = meta_words[sec_start + 2 * s]
                iv_off = meta_words[sec_start + 2 * s + 1]
                ikey = lowercase(pool_string(pool, ik_off))
                ival = pool_string(pool, iv_off)
                !isempty(ikey) && (info[ikey] = ival)
            end
        end

        push!(tracks, FPLTrack(
            uri = uri,
            path = path,
            subsong = subsong,
            filesize = fsize,
            timestamp = tstamp,
            duration = duration,
            rg_track_gain = rg_tg,
            rg_album_gain = rg_ag,
            rg_track_peak = rg_tp,
            rg_album_peak = rg_ap,
            tags = tags,
            info = info
        ))
    end

    return FPLPlaylist(tracks)
end

# Read whole file into memory once for fast parsing on network/WSL drives
function read_fpl(filepath::AbstractString)::FPLPlaylist
    return read_fpl(IOBuffer(read(filepath)))
end

"""
    write_fpl(filepath::AbstractString, playlist::FPLPlaylist)

Serialize an `FPLPlaylist` into a valid foobar2000 binary `.fpl` file.
"""
function write_fpl(filepath::AbstractString, playlist::FPLPlaylist)
    pool_io = IOBuffer()
    offsets = Dict{String, UInt32}()

    function intern!(s::AbstractString)::UInt32
        str = String(s)
        return get!(offsets, str) do
            off = UInt32(position(pool_io))
            write(pool_io, str, UInt8(0x00))
            off
        end
    end

    for t in playlist.tracks
        intern!(t.uri)
        for (k, vals) in t.tags
            intern!(uppercase(k))
            for v in vals
                intern!(v)
            end
        end
        for (k, v) in t.info
            intern!(lowercase(k))
            intern!(v)
        end
    end

    pool_bytes = take!(pool_io)

    open(filepath, "w") do io
        write(io, FPL_MAGIC)
        write(io, htol(UInt32(length(pool_bytes))), pool_bytes)
        write(io, htol(UInt32(length(playlist.tracks))))

        for t in playlist.tracks
            flat_tags = Tuple{String, String}[]
            for k in sort!(collect(keys(t.tags)))
                for v in t.tags[k]
                    push!(flat_tags, (uppercase(k), v))
                end
            end
            flat_info = [(lowercase(k), t.info[k]) for k in sort!(collect(keys(t.info)))]

            has_meta = !isempty(flat_tags) || !isempty(flat_info)
            flags = has_meta ? UInt32(0x11) : UInt32(0x10)

            write(io, htol(flags))
            write(io, htol(intern!(t.uri)))
            write(io, htol(t.subsong))
            write(io, htol(t.filesize))
            write(io, htol(t.timestamp))
            write(io, htol(t.duration))
            write(io, htol(t.rg_track_gain), htol(t.rg_album_gain), htol(t.rg_track_peak), htol(t.rg_album_peak))

                        if has_meta
                n_prim = UInt32(length(flat_tags))
                n_sec = UInt32(length(flat_info))
                sec_offset = UInt32(3 * n_prim + 1)
                mh = UInt32(3 + sec_offset + 2 * n_sec) # 4 + 3*n_prim + 2*n_sec

                write(io, htol(mh), htol(n_prim), htol(n_sec), htol(sec_offset))

                # Write `(k_id, k_off)` pairs in foobar2000's exact order (`k_id` first, `k_off` second)
                for (idx, (k, _)) in enumerate(flat_tags)
                    write(io, htol(UInt32(idx - 1)), htol(intern!(k)))
                end
                # Write sentinel `n_prim`
                write(io, htol(n_prim))

                # Write `n_prim` value offsets
                for (_, v) in flat_tags
                    write(io, htol(intern!(v)))
                end

                # Write `n_sec` secondary `(k_off, v_off)` pairs
                for (k, v) in flat_info
                    write(io, htol(intern!(k)), htol(intern!(v)))
                end
            end

        end
    end

    return nothing
end

end # module
