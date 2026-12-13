@testitem "Windows <-> WSL path helpers" begin
    using FoobarPlaylists

    @test wsl_to_windows_path("/mnt/c/Users/example/Music/song.flac") == "C:\\Users\\example\\Music\\song.flac"
    @test wsl_to_windows_path("/mnt/d/Library/track.mp3") == "D:\\Library\\track.mp3"
    @test wsl_to_windows_path("/home/user/local.flac") == "/home/user/local.flac"

    @test windows_to_wsl_path("C:\\Users\\example\\Music\\song.flac") == "/mnt/c/Users/example/Music/song.flac"
    @test windows_to_wsl_path("E:\\Archive\\test.wav") == "/mnt/e/Archive/test.wav"
    @test windows_to_wsl_path("/already/posix.ogg") == "/already/posix.ogg"

    # Drive roots, forward slashes, and paths that are left alone
    @test wsl_to_windows_path("/mnt/c") == "C:\\"
    @test wsl_to_windows_path("/mnt/c/") == "C:\\"
    @test wsl_to_windows_path("/mnt/wsl/x") == "/mnt/wsl/x"
    @test windows_to_wsl_path("C:/Users/me/a.flac") == "/mnt/c/Users/me/a.flac"
    @test windows_to_wsl_path("C:\\") == "/mnt/c"
    @test windows_to_wsl_path("C:") == "/mnt/c"
    @test windows_to_wsl_path("\\\\server\\share\\a.flac") == "\\\\server\\share\\a.flac"
    @test windows_to_wsl_path(SubString("xD:\\a", 2)) == "/mnt/d/a"
    for p in ("/mnt/e/Música/01 – a.flac", "/mnt/c")
        @test windows_to_wsl_path(wsl_to_windows_path(p)) == p
    end
end

@testitem "write_fpl & read_fpl binary round-trip" begin
    using FoobarPlaylists

    t1 = FPLTrack(
        uri = "file://C:\\Music\\Album\\01.flac",
        path = "C:\\Music\\Album\\01.flac",
        subsong = UInt32(0),
        filesize = UInt64(12_345_678),
        timestamp = UInt64(133_700_000_000_000_000),
        duration = 185.25,
        rg_track_gain = -4.25f0,
        rg_album_gain = -5.10f0,
        rg_track_peak = 0.98f0,
        rg_album_peak = 1.00f0,
        tags = Dict(
            "TITLE" => ["Track One"],
            "ARTIST" => ["Example Artist"],
            "ALBUM" => ["Example Album"],
            "GENRE" => ["Electronic"]
        ),
        info = Dict(
            "codec" => "FLAC",
            "bitrate" => "842",
            "samplerate" => "44100",
            "channels" => "2"
        )
    )

    t2 = FPLTrack(
        uri = "file://C:\\Music\\Album\\02.mp3",
        path = "C:\\Music\\Album\\02.mp3",
        filesize = UInt64(4_500_000),
        duration = 142.0,
        tags = Dict("TITLE" => ["Track Two"])
    )

    pl = FPLPlaylist([t1, t2])
    @test length(pl) == 2

    mktempdir() do dir
        fpl_path = joinpath(dir, "roundtrip.fpl")
        write_fpl(fpl_path, pl)

        @test read(fpl_path)[1:16] == FoobarPlaylists.FPL_MAGIC

        pl_read = read_fpl(fpl_path)
        @test length(pl_read) == 2

        r1 = pl_read[1]
        @test r1.uri == t1.uri
        @test r1.path == t1.path
        @test r1.filesize == t1.filesize
        @test r1.timestamp == t1.timestamp
        @test isapprox(r1.duration, 185.25; atol = 1e-6)
        @test isapprox(r1.rg_track_gain, -4.25f0; atol = 1e-4)
        @test isapprox(r1.rg_album_gain, -5.10f0; atol = 1e-4)
        @test isapprox(r1.rg_track_peak, 0.98f0; atol = 1e-4)
        @test isapprox(r1.rg_album_peak, 1.00f0; atol = 1e-4)
        @test r1.tags["TITLE"] == ["Track One"]
        @test r1.tags["ARTIST"] == ["Example Artist"]
        @test r1.info["codec"] == "FLAC"
        @test r1.info["samplerate"] == "44100"

        r2 = pl_read[2]
        @test r2.uri == t2.uri
        @test r2.rg_track_gain == -1000.0f0
        @test r2.rg_track_peak == -1.0f0
        @test r2.tags["TITLE"] == ["Track Two"]
    end
end

@testitem "FoobarPlaylistsAudioTagsExt scan_tags -> .fpl integration" begin
    using FoobarPlaylists
    using AudioTags

    ext = Base.get_extension(FoobarPlaylists, :FoobarPlaylistsAudioTagsExt)
    @test !isnothing(ext)

    mktempdir() do dir
        mp3_1 = joinpath(dir, "01_track.mp3")
        mp3_2 = joinpath(dir, "02_track.mp3")
        fake_mp3 = vcat(UInt8[0xff, 0xfb, 0x90, 0x00], zeros(UInt8, 16_000))

        write(mp3_1, fake_mp3)
        write_tags(mp3_1, AudioTag(
            title = "First Song",
            artist = "Studio Band",
            album = "Sessions",
            track = 1,
            extra = Dict("REPLAYGAIN_TRACK_GAIN" => ["-3.50 dB"], "REPLAYGAIN_TRACK_PEAK" => ["0.912345"])
        ))

        write(mp3_2, fake_mp3)
        write_tags(mp3_2, AudioTag(
            title = "Second Song",
            artist = "Studio Band",
            album = "Sessions",
            track = 2
        ))

        entries = scan_tags(dir)
        sort!(entries; by = e -> e.path)

        fpl_out = joinpath(dir, "scanned.fpl")
        write_fpl(fpl_out, entries; windows_paths = false)

        pl = read_fpl(fpl_out)
        @test length(pl) == 2
        @test pl[1].tags["TITLE"] == ["First Song"]
        @test pl[1].tags["ARTIST"] == ["Studio Band"]
        @test pl[1].tags["TRACKNUMBER"] == ["1"]
        @test isapprox(pl[1].rg_track_gain, -3.50f0; atol = 1e-3)
        @test isapprox(pl[1].rg_track_peak, 0.912345f0; atol = 1e-5)
        @test pl[1].info["codec"] == "MP3"
        @test pl[1].info["samplerate"] == "44100"
        @test isapprox(pl[1].duration, 1.0; atol = 0.02)

        @test pl[2].tags["TITLE"] == ["Second Song"]
        @test pl[2].rg_track_gain == -1000.0f0
    end
end

@testitem "foobar2000 metadata layout" begin
    using FoobarPlaylists
    const F = FoobarPlaylists

    # Build a playlist by hand in the layout foobar2000 uses: one key entry per tag,
    # pointing at its first value, so multi-value tags have fewer keys than values.
    pool = Vector{UInt8}("file://C:\\a.flac\0ARTIST\0TITLE\0A\0B\0T\0codec\0FLAC\0")
    off(s) = UInt32(first(findfirst(Vector{UInt8}(s * "\0"), pool)) - 1)
    function fpl_bytes(tracks)
        io = IOBuffer()
        write(io, F.FPL_MAGIC, UInt32(length(pool)), pool, UInt32(length(tracks)))
        for t in tracks
            write(io, t)
        end
        return take!(io)
    end
    function info_track(words; flags = 0x11)
        io = IOBuffer()
        write(io, UInt32(flags), off("file://C:\\a.flac"), UInt32(0),
              UInt64(10), UInt64(20), 1.5, -1f0, -2f0, 0.5f0, 0.25f0,
              UInt32(length(words)), UInt32.(words))
        return take!(io)
    end

    # ARTIST => [A, B], TITLE => [T]; info codec => FLAC
    pk, pv, ns = 2, 3, 1
    words = [pk, ns, 2pk + 1 + pv,
             0, off("ARTIST"), 2, off("TITLE"),
             pv, off("A"), off("B"), off("T"),
             off("codec"), off("FLAC")]
    bare = vcat(reinterpret(UInt8, UInt32[0x00, off("file://C:\\a.flac"), 3]))

    pl = read_fpl(IOBuffer(fpl_bytes([info_track(words), bare, info_track(words)])))
    @test length(pl) == 3
    t = pl[1]
    @test t.tags == Dict("ARTIST" => ["A", "B"], "TITLE" => ["T"])
    @test t.info == Dict("codec" => "FLAC")
    @test (t.filesize, t.timestamp, t.duration) == (10, 20, 1.5)
    @test (t.rg_album_gain, t.rg_track_gain, t.rg_album_peak, t.rg_track_peak) == (-1f0, -2f0, 0.5f0, 0.25f0)

    # A track without extended info carries only flags, uri and subsong
    @test pl[2].path == "C:\\a.flac" && pl[2].subsong == 3 && isempty(pl[2].tags)
    @test pl[2].rg_track_gain == F.RG_GAIN_UNSET
    @test pl[3].tags == t.tags

    # Keys do not leak between tracks
    words_notitle = [1, 0, 2 + 1 + 1, 0, off("ARTIST"), 1, off("A")]
    pl2 = read_fpl(IOBuffer(fpl_bytes([info_track(words), info_track(words_notitle)])))
    @test pl2[2].tags == Dict("ARTIST" => ["A"])

    # Corrupt metadata blocks raise ArgumentError, not BoundsError
    @test_throws ArgumentError read_fpl(IOBuffer(fpl_bytes([info_track([1])])))
    @test_throws ArgumentError read_fpl(IOBuffer(fpl_bytes([info_track([2, 0, 3, 0, 1])])))
    @test_throws ArgumentError read_fpl(IOBuffer(UInt8[1, 2, 3]))

    # Reading starts at the current stream position
    io = IOBuffer(vcat(b"junk", fpl_bytes([bare])))
    skip(io, 4)
    @test length(read_fpl(io)) == 1
end

@testitem "write_fpl edge cases" begin
    using FoobarPlaylists

    tracks = [
        FPLTrack(uri = "file://C:\\Música\\01 – Tängo.flac", path = "C:\\Música\\01 – Tängo.flac",
                 tags = Dict("ARTIST" => ["Ånon", "Bé"], "TITLE" => ["Ñ"], "EMPTY" => String[]),
                 info = Dict("codec" => "FLAC")),
        FPLTrack(uri = "file://C:\\b.mp3", path = "C:\\b.mp3", duration = 3.0),
    ]
    io = IOBuffer()
    write_fpl(io, FPLPlaylist(tracks))
    pl = read_fpl(seekstart(io))
    @test pl[1].path == tracks[1].path
    @test pl[1].tags == Dict("ARTIST" => ["Ånon", "Bé"], "TITLE" => ["Ñ"])
    @test pl[1].info == tracks[1].info
    @test isempty(pl[2].tags) && pl[2].duration == 3.0

    # Strings are deduplicated in the pool
    bytes = take!(seekstart(io))
    @test length(findall(Vector{UInt8}("Ånon"), bytes)) == 1

    # NUL bytes cannot be represented in the pool
    bad = FPLTrack(uri = "u", path = "p", tags = Dict("TITLE" => ["a\0b"]))
    @test_throws ArgumentError write_fpl(IOBuffer(), FPLPlaylist([bad]))
end

@testitem "FPLTrack normalisation and FPLPlaylist interface" begin
    using FoobarPlaylists

    t = FPLTrack(uri = "file://C:\\x\\Song.flac", path = "C:\\x\\Song.flac", rg_track_gain = NaN,
                 tags = Dict("Title" => ["a"], "TITLE" => ["b"]), info = Dict("Codec" => "FLAC"))
    @test sort(t.tags["TITLE"]) == ["a", "b"]
    @test length(t.tags) == 1
    @test t.info["codec"] == "FLAC" && collect(keys(t.info)) == ["Codec"]
    @test t.rg_track_gain == FoobarPlaylists.RG_GAIN_UNSET
    @test_throws ArgumentError FPLTrack(uri = "u", path = "p", info = Dict("Codec" => "A", "codec" => "B"))

    empty_title = FPLTrack(uri = "", path = "C:\\x\\Other.mp3", tags = Dict("TITLE" => String[]))
    pl = FPLPlaylist([t, empty_title])
    @test pl isa AbstractVector{FPLTrack}
    @test eltype(pl) == FPLTrack
    @test pl[end] === empty_title
    @test pl[1:1] == [t]
    @test collect(pl) isa Vector{FPLTrack}
    @test map(x -> x.path, pl) == ["C:\\x\\Song.flac", "C:\\x\\Other.mp3"]

    shown = sprint(show, MIME"text/plain"(), pl)
    @test occursin("2 tracks", shown) && occursin("Other.mp3", shown)
    @test sprint(show, pl) == "FPLPlaylist(2 tracks, 0 min)"
end

@testitem "write_fpl to a path is atomic" begin
    using FoobarPlaylists

    mktempdir() do dir
        path = joinpath(dir, "p.fpl")
        good = FPLPlaylist([FPLTrack(uri = "file://C:\\a.flac", path = "C:\\a.flac")])
        write_fpl(path, good)
        original = read(path)

        bad = FPLPlaylist([FPLTrack(uri = "u\0", path = "p")])
        @test_throws ArgumentError write_fpl(path, bad)
        @test read(path) == original          # untouched on failure
        @test readdir(dir) == ["p.fpl"]       # no temporary files left behind
    end
end

@testitem "real foobar2000 playlists (local only)" begin
    using FoobarPlaylists

    # Real-world .fpl files are kept out of git (see .gitignore). Put them in
    # `playlists/` at the package root, or point FPL_TEST_DIR at a folder.
    dir = get(ENV, "FPL_TEST_DIR", joinpath(pkgdir(FoobarPlaylists), "playlists"))
    files = isdir(dir) ? filter(endswith(".fpl"), readdir(dir; join = true)) : String[]
    if isempty(files)
        @info "No local .fpl files in $dir; skipping real-playlist tests"
    end

    # Exact comparison: FieldDicts as ordered pairs, so key case and order count
    exact(x) = x isa FieldDict ? collect(x) : x
    fields(t) = Tuple(exact(getfield(t, k)) for k in fieldnames(FPLTrack))
    unset_or(lo, hi, sentinel) = x -> x == sentinel || lo <= x <= hi

    for f in files
        io = IOBuffer(read(f))
        pl = read_fpl(io)
        @test eof(io)                         # every byte accounted for
        @test !isempty(pl)
        @test all(t -> startswith(t.uri, "file://") || !isempty(t.uri), pl)

        # ReplayGain slots: gains in dB, peaks as linear amplitude
        @test all(unset_or(-30, 30, FoobarPlaylists.RG_GAIN_UNSET), (t.rg_album_gain for t in pl))
        @test all(unset_or(-30, 30, FoobarPlaylists.RG_GAIN_UNSET), (t.rg_track_gain for t in pl))
        @test all(unset_or(0, 4, FoobarPlaylists.RG_PEAK_UNSET), (t.rg_album_peak for t in pl))
        @test all(unset_or(0, 4, FoobarPlaylists.RG_PEAK_UNSET), (t.rg_track_peak for t in pl))

        # Album vs track order: within an album the album gain is (mostly) constant,
        # the track gain is not.
        albums = Dict{Tuple{String, String}, Vector{FPLTrack}}()
        for t in pl
            haskey(t.tags, "ALBUM") && t.rg_album_gain != FoobarPlaylists.RG_GAIN_UNSET || continue
            key = (first(t.tags["ALBUM"]), first(get(t.tags, "ALBUM ARTIST", [""])))
            push!(get!(Vector{FPLTrack}, albums, key), t)
        end
        multi = [g for g in values(albums) if length(unique(t -> t.rg_track_gain, g)) > 1]
        if !isempty(multi)
            n_const(field) = count(g -> allequal(getfield.(g, field)), multi)
            @test n_const(:rg_album_gain) > n_const(:rg_track_gain)
        end

        # read -> write -> read is lossless
        out = IOBuffer()
        write_fpl(out, pl)
        pl2 = read_fpl(seekstart(out))
        @test length(pl2) == length(pl)
        @test all(fields(a) == fields(b) for (a, b) in zip(pl, pl2))
    end
end

@testitem "FieldDict: case-insensitive keys that keep their case" begin
    using FoobarPlaylists

    d = FieldDict("title" => "a", "Artist" => "b")
    @test d isa AbstractDict{String, String}
    @test d["TITLE"] == "a" && d["artist"] == "b" && get(d, "ALBUM", nothing) === nothing
    @test haskey(d, "Title") && !haskey(d, :title)
    @test collect(keys(d)) == ["title", "Artist"]            # insertion order, original case
    d["TITLE"] = "c"                                          # overwrite keeps first spelling
    @test collect(d) == ["title" => "c", "Artist" => "b"]
    @test get!(d, "ALBUM", "x") == "x" && collect(keys(d))[end] == "ALBUM"
    @test pop!(d, "album") == "x" && length(d) == 2
    @test delete!(copy(d), "ARTIST") |> length == 1 && length(d) == 2
    @test d == FieldDict("TITLE" => "c", "artist" => "b")     # == ignores case and order
    @test hash(d) == hash(FieldDict("ARTIST" => "b", "Title" => "c"))
    @test_throws KeyError d["missing"]
    @test filter(p -> p.second == "b", d) == FieldDict("Artist" => "b")
    @test FieldDict("Ä" => 1)["ä"] == 1                       # Unicode case folding

    # Key case survives a read/write round trip; lookups ignore case
    t = FPLTrack(uri = "file://C:\\a.flac", path = "C:\\a.flac",
                 tags = Dict("title" => ["x"], "MusicBrainz Album Id" => ["m"], "TDJ_ALBUM" => ["y"]),
                 info = Dict("codec" => "FLAC", "Encoding" => "lossless"))
    io = IOBuffer()
    write_fpl(io, FPLPlaylist([t]))
    r = read_fpl(seekstart(io))[1]
    @test collect(keys(r.tags)) == ["MusicBrainz Album Id", "TDJ_ALBUM", "title"]   # sorted ignoring case
    @test r.tags["TITLE"] == ["x"] && r.tags["musicbrainz album id"] == ["m"]
    @test collect(keys(r.info)) == ["codec", "Encoding"]
    @test r.tags == t.tags && r.info == t.info
end
