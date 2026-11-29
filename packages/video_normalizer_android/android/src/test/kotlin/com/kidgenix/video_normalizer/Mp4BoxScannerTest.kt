package com.kidgenix.video_normalizer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.nio.charset.StandardCharsets

/** JVM unit tests for [Mp4BoxScanner], on files assembled box by box. */
class Mp4BoxScannerTest {
    // ---- builders ----

    private fun u32(value: Long) =
        byteArrayOf(
            (value ushr 24).toByte(),
            (value ushr 16).toByte(),
            (value ushr 8).toByte(),
            value.toByte(),
        )

    private fun fourCc(type: String) = type.toByteArray(StandardCharsets.ISO_8859_1)

    private fun concat(vararg parts: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        parts.forEach(out::write)
        return out.toByteArray()
    }

    private fun box(
        type: String,
        vararg payload: ByteArray,
    ): ByteArray {
        val body = concat(*payload)
        return concat(u32(8L + body.size), fourCc(type), body)
    }

    private fun ftyp(
        major: String,
        vararg compatible: String,
    ) = box("ftyp", fourCc(major), u32(512), *compatible.map(::fourCc).toTypedArray())

    private fun mdhd(
        timescale: Long,
        duration: Long,
    ) = box("mdhd", u32(0), u32(0), u32(0), u32(timescale), u32(duration), u32(0))

    private fun hdlr(handler: String) = box("hdlr", u32(0), u32(0), fourCc(handler), ByteArray(12), byteArrayOf(0))

    private fun stsz(vararg sizes: Long) = box("stsz", u32(0), u32(0), u32(sizes.size.toLong()), *sizes.map(::u32).toTypedArray())

    private fun uniformStsz(
        size: Long,
        count: Long,
    ) = box("stsz", u32(0), u32(size), u32(count))

    private fun trak(
        handler: String,
        timescale: Long,
        duration: Long,
        sampleSizes: ByteArray,
    ) = box(
        "trak",
        box("tkhd", ByteArray(84)),
        box("mdia", mdhd(timescale, duration), hdlr(handler), box("minf", box("stbl", sampleSizes))),
    )

    /** An Android-style location box: length, language, ISO 6709 text. */
    private fun xyz(): ByteArray {
        val text = "+37.7749-122.4194/".toByteArray(StandardCharsets.US_ASCII)
        return box("©xyz", byteArrayOf(0, text.size.toByte(), 0x15, 0xC7.toByte()), text)
    }

    private fun keys(vararg names: String): ByteArray {
        val entries =
            names.map { name ->
                val value = name.toByteArray(StandardCharsets.UTF_8)
                concat(u32(8L + value.size), fourCc("mdta"), value)
            }
        return box("keys", u32(0), u32(names.size.toLong()), *entries.toTypedArray())
    }

    private fun videoTrak() = trak("vide", 30000, 300000, stsz(1000, 2000, 3000))

    private fun audioTrak() = trak("soun", 48000, 480000, uniformStsz(100, 469))

    private fun scan(vararg boxes: ByteArray) = Mp4BoxScanner.scan(ArrayByteSource(concat(*boxes)))

    private val mdat = box("mdat", ByteArray(64))

    // ---- container and atom order ----

    @Test
    fun fastStartMp4() {
        val result = scan(ftyp("isom", "isom", "iso2", "avc1", "mp41"), box("moov", videoTrak(), audioTrak()), mdat)
        assertEquals("mp4", result.container)
        assertEquals("isom", result.majorBrand)
        assertEquals(listOf("isom", "iso2", "avc1", "mp41"), result.compatibleBrands)
        assertEquals(listOf("ftyp", "moov", "mdat"), result.topLevelBoxes)
        assertEquals(true, result.isFastStart)
        assertFalse(result.isTruncated)
        assertFalse(result.isFragmented)
    }

    @Test
    fun indexAtTheEndIsNotFastStart() {
        val result = scan(ftyp("mp42", "mp42", "isom"), box("free"), mdat, box("moov", videoTrak()))
        assertEquals("mp4", result.container)
        assertEquals(false, result.isFastStart)
        assertEquals(listOf("ftyp", "free", "mdat", "moov"), result.topLevelBoxes)
    }

    @Test
    fun quickTimeBrandIsMov() {
        val result = scan(ftyp("qt  ", "qt  "), box("wide"), mdat, box("moov", videoTrak()))
        assertEquals("mov", result.container)
        assertEquals("qt  ", result.majorBrand)
        assertEquals(false, result.isFastStart)
    }

    @Test
    fun oldQuickTimeFileWithoutFtypIsMov() {
        assertEquals("mov", scan(box("moov", videoTrak()), mdat).container)
    }

    @Test
    fun threeGppBrands() {
        assertEquals("3gp", scan(ftyp("3gp4", "3gp4", "isom"), box("moov", videoTrak()), mdat).container)
        assertEquals("3gp", scan(ftyp("3g2a", "3g2a"), box("moov", videoTrak()), mdat).container)
    }

    @Test
    fun matroskaAndWebmAreRecognisedByTheirMagic() {
        val ebml = byteArrayOf(0x1A, 0x45, 0xDF.toByte(), 0xA3.toByte(), 0x01, 0, 0, 0, 0, 0, 0, 0x1F, 0x42, 0x82.toByte(), 0x84.toByte())
        val webm = Mp4BoxScanner.scan(ArrayByteSource(concat(ebml, "webm".toByteArray(), ByteArray(64))))
        assertEquals("webm", webm.container)
        assertNull("atom order is meaningless outside ISO BMFF", webm.isFastStart)
        val mkv = Mp4BoxScanner.scan(ArrayByteSource(concat(ebml, "matroska".toByteArray(), ByteArray(64))))
        assertEquals("matroska", mkv.container)
    }

    @Test
    fun textAndEmptyFilesHaveNoContainer() {
        val text = "This is a text file that was renamed to .mp4.\n".repeat(20).toByteArray()
        val result = Mp4BoxScanner.scan(ArrayByteSource(text))
        assertNull(result.container)
        assertNull(result.isFastStart)
        assertTrue(result.topLevelBoxes.isEmpty())
        assertNull(Mp4BoxScanner.scan(ArrayByteSource(ByteArray(0))).container)
        assertNull(Mp4BoxScanner.scan(ArrayByteSource(ByteArray(5))).container)
    }

    @Test
    fun sixtyFourBitBoxSizesAreFollowed() {
        val payload = ByteArray(32)
        val largeMdat = concat(u32(1), fourCc("mdat"), u32(0), u32(16L + payload.size), payload)
        val result = scan(ftyp("isom"), largeMdat, box("moov", videoTrak()))
        assertEquals(listOf("ftyp", "mdat", "moov"), result.topLevelBoxes)
        assertEquals(false, result.isFastStart)
    }

    @Test
    fun fragmentedFilesAreFlagged() {
        val result = scan(ftyp("iso5"), box("moov", videoTrak(), box("mvex")), box("moof"), mdat)
        assertTrue(result.isFragmented)
        assertEquals(true, result.isFastStart)
    }

    // ---- truncation ----

    @Test
    fun aFileCutShortIsDetected() {
        // The index survived, but mdat promises more bytes than are present.
        val full = concat(ftyp("isom"), box("moov", videoTrak()), box("mdat", ByteArray(1000)))
        val cut = full.copyOf(full.size - 600)
        val result = Mp4BoxScanner.scan(ArrayByteSource(cut))
        assertTrue(result.isTruncated)
        assertEquals("mp4", result.container)
        assertEquals(true, result.isFastStart)
    }

    @Test
    fun aFileThatLostItsIndexIsDetected() {
        val full = concat(ftyp("isom"), box("mdat", ByteArray(1000)), box("moov", videoTrak()))
        val cut = full.copyOf(full.size * 6 / 10)
        val result = Mp4BoxScanner.scan(ArrayByteSource(cut))
        assertTrue(result.isTruncated)
        assertNull(result.moovOffset)
    }

    @Test
    fun anIntactFileIsNotTruncated() {
        assertFalse(scan(ftyp("isom"), box("moov", videoTrak()), box("mdat", ByteArray(1000))).isTruncated)
        // A box of size zero legitimately extends to the end of the file.
        val openEnded = concat(ftyp("isom"), box("moov", videoTrak()), u32(0), fourCc("mdat"), ByteArray(100))
        assertFalse(Mp4BoxScanner.scan(ArrayByteSource(openEnded)).isTruncated)
    }

    // ---- sample tables ----

    @Test
    fun sampleTablesGiveExactCountsSizesAndBitrates() {
        val result = scan(ftyp("isom"), box("moov", videoTrak(), audioTrak()), mdat)
        val video = result.firstTrack("vide")!!
        assertEquals(3L, video.sampleCount)
        assertEquals(6000L, video.totalSampleBytes)
        assertEquals(10_000_000L, video.durationUs)
        assertEquals(4800L, video.bitrate) // 6000 bytes * 8 / 10 s

        val audio = result.firstTrack("soun")!!
        assertEquals(469L, audio.sampleCount)
        assertEquals(46_900L, audio.totalSampleBytes)
        assertEquals(10_000_000L, audio.durationUs)
        assertEquals(37_520L, audio.bitrate)
        assertNull(result.firstTrack("meta"))
    }

    @Test
    fun compactSampleSizeTablesAreRead() {
        // stz2 with 8-bit entries.
        val stz2 = box("stz2", u32(0), byteArrayOf(0, 0, 0, 8), u32(4), byteArrayOf(10, 20, 30, 40))
        val result = scan(ftyp("isom"), box("moov", trak("vide", 1000, 4000, stz2)), mdat)
        assertEquals(4L, result.firstTrack("vide")!!.sampleCount)
        assertEquals(100L, result.firstTrack("vide")!!.totalSampleBytes)
    }

    @Test
    fun versionOneMediaHeadersAreRead() {
        val mdhdV1 =
            box(
                "mdhd",
                byteArrayOf(1, 0, 0, 0),
                ByteArray(16), // creation and modification time, 64 bits each
                u32(90000),
                u32(0),
                u32(900000),
                u32(0),
            )
        val track =
            box(
                "trak",
                box("mdia", mdhdV1, hdlr("vide"), box("minf", box("stbl", stsz(500)))),
            )
        val video = scan(ftyp("isom"), box("moov", track), mdat).firstTrack("vide")!!
        assertEquals(90000L, video.timescale)
        assertEquals(10_000_000L, video.durationUs)
    }

    // ---- identifying metadata ----

    @Test
    fun cleanFileHasNoIdentifyingMetadata() {
        // The muxer's own tag ("©too") is not a device identifier.
        val ilst = box("ilst", box("©too", box("data", u32(1), u32(0), "Lavf62.1.100".toByteArray())))
        val meta = box("meta", u32(0), hdlr("mdir"), ilst)
        val result = scan(ftyp("isom"), box("moov", videoTrak(), box("udta", meta)), mdat)
        assertFalse(result.hasLocationMetadata)
        assertFalse(result.hasDeviceMetadata)
    }

    @Test
    fun androidLocationBoxIsFound() {
        val result = scan(ftyp("isom"), box("moov", videoTrak(), box("udta", xyz())), mdat)
        assertTrue(result.hasLocationMetadata)
        assertEquals(listOf("udta:©xyz"), result.locationEntries)
        assertFalse(result.hasDeviceMetadata)
    }

    @Test
    fun threeGppLocationBoxIsFound() {
        val result = scan(ftyp("isom"), box("moov", videoTrak(), box("udta", box("loci", ByteArray(24)))), mdat)
        assertEquals(listOf("udta:loci"), result.locationEntries)
    }

    @Test
    fun quickTimeKeysAreFoundInBothMetaLayouts() {
        val appleKeys =
            keys(
                "com.apple.quicktime.location.ISO6709",
                "com.apple.quicktime.make",
                "com.apple.quicktime.model",
                "com.apple.quicktime.software",
                "com.apple.quicktime.creationdate",
            )
        // QuickTime layout: `meta` is a plain container.
        val quickTime = scan(ftyp("qt  "), mdat, box("moov", videoTrak(), box("meta", hdlr("mdta"), appleKeys)))
        assertEquals(listOf("keys:com.apple.quicktime.location.ISO6709"), quickTime.locationEntries)
        assertEquals(
            listOf("keys:com.apple.quicktime.make", "keys:com.apple.quicktime.model", "keys:com.apple.quicktime.software"),
            quickTime.deviceEntries,
        )

        // ISO layout: `meta` is a full box with four bytes of version and flags.
        val androidKeys = keys("com.android.version", "com.android.manufacturer", "com.android.model", "com.android.capture.fps")
        val iso = scan(ftyp("isom"), box("moov", videoTrak(), box("meta", u32(0), hdlr("mdta"), androidKeys)), mdat)
        assertFalse(iso.hasLocationMetadata)
        assertEquals(
            listOf("keys:com.android.version", "keys:com.android.manufacturer", "keys:com.android.model"),
            iso.deviceEntries,
        )
    }

    @Test
    fun deviceBoxesAndXmpAreFound() {
        val udta = box("udta", box("©mak", ByteArray(8)), box("©mod", ByteArray(8)), box("XMP_", ByteArray(8)))
        val result = scan(ftyp("qt  "), mdat, box("moov", videoTrak(), udta))
        assertEquals(listOf("udta:©mak", "udta:©mod", "udta:XMP_"), result.deviceEntries)

        val xmpUuid =
            byteArrayOf(
                0xBE.toByte(),
                0x7A,
                0xCF.toByte(),
                0xCB.toByte(),
                0x97.toByte(),
                0xA9.toByte(),
                0x42,
                0xE8.toByte(),
                0x9C.toByte(),
                0x71,
                0x99.toByte(),
                0x94.toByte(),
                0x91.toByte(),
                0xE3.toByte(),
                0xAF.toByte(),
                0xAC.toByte(),
            )
        val withUuid = scan(ftyp("isom"), box("moov", videoTrak()), box("uuid", xmpUuid, ByteArray(40)), mdat)
        assertEquals(listOf("uuid:xmp"), withUuid.deviceEntries)
        val otherUuid = scan(ftyp("isom"), box("moov", videoTrak()), box("uuid", ByteArray(16), ByteArray(40)), mdat)
        assertFalse(otherUuid.hasDeviceMetadata)
    }

    @Test
    fun keyClassification() {
        assertTrue(Mp4BoxScanner.isLocationKey("com.apple.quicktime.location.ISO6709"))
        assertTrue(Mp4BoxScanner.isLocationKey("com.apple.quicktime.location.accuracy.horizontal"))
        assertFalse(Mp4BoxScanner.isLocationKey("com.apple.quicktime.creationdate"))
        assertTrue(Mp4BoxScanner.isDeviceKey("com.android.model"))
        assertFalse(Mp4BoxScanner.isDeviceKey("com.android.capture.fps"))
    }

    // ---- robustness ----

    @Test
    fun malformedSizesNeverThrow() {
        // A child box that claims to be larger than its parent.
        val broken = concat(ftyp("isom"), u32(40), fourCc("moov"), u32(0x7FFFFFFF), fourCc("trak"), ByteArray(24), mdat)
        val result = Mp4BoxScanner.scan(ArrayByteSource(broken))
        assertEquals("mp4", result.container)

        // A size smaller than the header itself stops the walk without looping.
        val tiny = concat(ftyp("isom"), u32(4), fourCc("moov"), ByteArray(64))
        assertEquals(listOf("ftyp"), Mp4BoxScanner.scan(ArrayByteSource(tiny)).topLevelBoxes)

        // A keys box whose entry sizes run past its end.
        val badKeys = box("keys", u32(0), u32(1000), u32(0x00FFFFFF), fourCc("mdta"), ByteArray(4))
        val withBadKeys = scan(ftyp("isom"), box("moov", box("meta", hdlr("mdta"), badKeys)), mdat)
        assertFalse(withBadKeys.hasLocationMetadata)
    }
}
