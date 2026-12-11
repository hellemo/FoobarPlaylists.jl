@testitem "Windows <-> WSL path helpers" begin
    using FoobarPlaylists

    @test wsl_to_windows_path("/mnt/c/Users/example/Music/song.flac") == "C:\\Users\\example\\Music\\song.flac"
    @test wsl_to_windows_path("/mnt/d/Library/track.mp3") == "D:\\Library\\track.mp3"
    @test wsl_to_windows_path("/home/user/local.flac") == "/home/user/local.flac"

    @test windows_to_wsl_path("C:\\Users\\example\\Music\\song.flac") == "/mnt/c/Users/example/Music/song.flac"
    @test windows_to_wsl_path("E:\\Archive\\test.wav") == "/mnt/e/Archive/test.wav"
    @test windows_to_wsl_path("/already/posix.ogg") == "/already/posix.ogg"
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
