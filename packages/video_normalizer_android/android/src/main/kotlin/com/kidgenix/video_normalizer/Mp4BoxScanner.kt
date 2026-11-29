package com.kidgenix.video_normalizer

import java.io.IOException
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.charset.StandardCharsets

/** Random-access bytes. Lets the scanner run on files and, in tests, on arrays. */
internal interface ByteSource {
    val size: Long

    /** Reads up to [length] bytes at [position] into [dst]; returns the count read. */
    fun read(
        position: Long,
        dst: ByteArray,
        length: Int,
    ): Int
}

internal class ChannelByteSource(
    private val channel: FileChannel,
) : ByteSource {
    override val size: Long get() = channel.size()

    override fun read(
        position: Long,
        dst: ByteArray,
        length: Int,
    ): Int {
        val buffer = ByteBuffer.wrap(dst, 0, length)
        var total = 0
        while (buffer.hasRemaining()) {
            val read = channel.read(buffer, position + total)
            if (read <= 0) break
            total += read
        }
        return total
    }
}

internal class ArrayByteSource(
    private val bytes: ByteArray,
) : ByteSource {
    override val size: Long get() = bytes.size.toLong()

    override fun read(
        position: Long,
        dst: ByteArray,
        length: Int,
    ): Int {
        if (position >= bytes.size) return 0
        val count = minOf(length.toLong(), bytes.size - position).toInt()
        System.arraycopy(bytes, position.toInt(), dst, 0, count)
        return count
    }
}

/** Sample-table totals of one track, read from `stsz` and `mdhd`. */
internal data class TrackSampleStats(
    /** `vide`, `soun`, or another handler type. */
    val handlerType: String,
    val sampleCount: Long,
    val totalSampleBytes: Long,
    val timescale: Long,
    val durationInTimescale: Long,
) {
    val durationUs: Long?
        get() = if (timescale > 0 && durationInTimescale > 0) durationInTimescale * 1_000_000L / timescale else null

    /** The exact average bitrate of the track's samples, in bits per second. */
    val bitrate: Long?
        get() {
            val duration = durationUs ?: return null
            if (totalSampleBytes <= 0) return null
            return totalSampleBytes * 8L * 1_000_000L / duration
        }
}

/** What the box structure of a file says, without touching any media data. */
internal data class ContainerScan(
    /** `mp4`, `mov`, `3gp`, `webm`, `matroska`, or null when unrecognised. */
    val container: String?,
    val majorBrand: String?,
    val compatibleBrands: List<String>,
    val moovOffset: Long?,
    val mdatOffset: Long?,
    val isFragmented: Boolean,
    /** Metadata entries that reveal where the video was recorded. */
    val locationEntries: List<String>,
    /** Metadata entries that identify the recording device or its software. */
    val deviceEntries: List<String>,
    val tracks: List<TrackSampleStats>,
    val topLevelBoxes: List<String>,
    /**
     * Whether a top-level box claims more bytes than the file holds, which
     * means the file was cut short (an interrupted copy or download).
     */
    val isTruncated: Boolean,
) {
    /** Whether `moov` precedes the media data; null outside ISO BMFF. */
    val isFastStart: Boolean?
        get() {
            val moov = moovOffset ?: return null
            val mdat = mdatOffset ?: return if (isFragmented) true else null
            return moov < mdat
        }

    val hasLocationMetadata: Boolean get() = locationEntries.isNotEmpty()
    val hasDeviceMetadata: Boolean get() = deviceEntries.isNotEmpty()

    fun firstTrack(handlerType: String): TrackSampleStats? = tracks.firstOrNull { it.handlerType == handlerType }
}

/**
 * Reads the box structure of an ISO base media file (MP4, MOV, 3GP).
 *
 * It answers questions the platform's `MediaExtractor` does not: whether the
 * index precedes the media data (fast-start), which brand the file declares,
 * whether location or device metadata is present, and the exact size of each
 * track's samples. Only box headers and a few small boxes are read; media
 * data is never touched, so the cost does not depend on the file size.
 */
internal object Mp4BoxScanner {
    private const val MAX_BOXES_PER_LEVEL = 4096
    private const val MAX_SMALL_BOX_BYTES = 1 shl 20
    private const val TABLE_CHUNK_BYTES = 64 * 1024

    private val EBML_MAGIC = byteArrayOf(0x1A, 0x45, 0xDF.toByte(), 0xA3.toByte())
    private val XMP_UUID =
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

    private val TOP_LEVEL_TYPES =
        setOf(
            "ftyp",
            "styp",
            "moov",
            "mdat",
            "free",
            "skip",
            "wide",
            "pnot",
            "sidx",
            "moof",
            "mfra",
            "uuid",
            "meta",
        )
    private val META_CHILD_TYPES = setOf("hdlr", "keys", "ilst", "mhdr", "free", "skip", "xml ", "dinf", "iloc")

    private val LOCATION_BOXES = setOf("©xyz", "loci")
    private val DEVICE_BOXES = setOf("©mak", "©mod", "©swr", "XMP_")
    private val DEVICE_KEYS =
        setOf(
            "com.apple.quicktime.make",
            "com.apple.quicktime.model",
            "com.apple.quicktime.software",
            "com.android.manufacturer",
            "com.android.model",
            "com.android.version",
        )

    /** Whether a QuickTime metadata key reveals a location. */
    fun isLocationKey(key: String): Boolean = key.startsWith("com.apple.quicktime.location")

    /** Whether a QuickTime metadata key identifies the device or its software. */
    fun isDeviceKey(key: String): Boolean = key in DEVICE_KEYS

    private data class Box(
        val type: String,
        val start: Long,
        val headerSize: Int,
        /** The end of the box, clamped to its parent. */
        val end: Long,
        /** Where the box ends according to its own header. */
        val declaredEnd: Long,
    ) {
        val bodyStart: Long get() = start + headerSize
        val bodySize: Long get() = end - bodyStart
    }

    private class State {
        var majorBrand: String? = null
        val compatibleBrands = mutableListOf<String>()
        var moovOffset: Long? = null
        var mdatOffset: Long? = null
        var fragmented = false
        val locationEntries = mutableListOf<String>()
        val deviceEntries = mutableListOf<String>()
        val tracks = mutableListOf<TrackSampleStats>()
        val topLevel = mutableListOf<String>()
        var truncated = false
    }

    /** Scans [source]. Never throws for malformed input; it returns what it could read. */
    fun scan(source: ByteSource): ContainerScan {
        val state = State()
        var container: String? = null
        try {
            val magic = ByteArray(64)
            val read = source.read(0L, magic, magic.size)
            if (read >= 4 && magic.copyOfRange(0, 4).contentEquals(EBML_MAGIC)) {
                val head = String(magic, 0, read, StandardCharsets.ISO_8859_1)
                container = if (head.contains("webm")) "webm" else "matroska"
            } else {
                container = scanTopLevel(source, state)
            }
        } catch (_: IOException) {
            // A truncated or unreadable file yields a partial scan.
        } catch (_: RuntimeException) {
            // Malformed sizes must never crash analysis.
        }
        return ContainerScan(
            container = container,
            majorBrand = state.majorBrand,
            compatibleBrands = state.compatibleBrands,
            moovOffset = state.moovOffset,
            mdatOffset = state.mdatOffset,
            isFragmented = state.fragmented,
            locationEntries = state.locationEntries,
            deviceEntries = state.deviceEntries,
            tracks = state.tracks,
            topLevelBoxes = state.topLevel,
            isTruncated = state.truncated,
        )
    }

    private fun scanTopLevel(
        source: ByteSource,
        state: State,
    ): String? {
        var recognised = false
        forEachBox(source, 0L, source.size) { box ->
            if (state.topLevel.isEmpty() && box.type !in TOP_LEVEL_TYPES) {
                return@forEachBox false // Not an ISO base media file.
            }
            recognised = true
            state.topLevel.add(box.type)
            if (box.declaredEnd > source.size) state.truncated = true
            when (box.type) {
                "ftyp" -> {
                    readBrands(source, box, state)
                }

                "moov" -> {
                    if (state.moovOffset == null) {
                        state.moovOffset = box.start
                        scanMoov(source, box, state)
                    }
                }

                "mdat" -> {
                    if (state.mdatOffset == null) state.mdatOffset = box.start
                }

                "moof" -> {
                    state.fragmented = true
                }

                "uuid" -> {
                    if (isXmpUuid(source, box)) state.deviceEntries.add("uuid:xmp")
                }
            }
            true
        }
        if (!recognised) return null
        val brand = state.majorBrand
        return when {
            brand == null -> if (state.moovOffset != null) "mov" else null
            brand == "qt  " -> "mov"
            brand.startsWith("3gp") || brand.startsWith("3g2") -> "3gp"
            else -> "mp4"
        }
    }

    private fun readBrands(
        source: ByteSource,
        box: Box,
        state: State,
    ) {
        val length = minOf(box.bodySize, 4096L).toInt()
        if (length < 8) return
        val bytes = ByteArray(length)
        if (source.read(box.bodyStart, bytes, length) < 8) return
        state.majorBrand = fourCc(bytes, 0)
        var offset = 8
        while (offset + 4 <= length) {
            state.compatibleBrands.add(fourCc(bytes, offset))
            offset += 4
        }
    }

    private fun scanMoov(
        source: ByteSource,
        moov: Box,
        state: State,
    ) {
        forEachBox(source, moov.bodyStart, moov.end) { box ->
            when (box.type) {
                "udta" -> scanUserData(source, box, state)
                "meta" -> scanMeta(source, box, state)
                "trak" -> scanTrack(source, box, state)
                "mvex" -> state.fragmented = true
                "uuid" -> if (isXmpUuid(source, box)) state.deviceEntries.add("uuid:xmp")
            }
            true
        }
    }

    private fun scanUserData(
        source: ByteSource,
        udta: Box,
        state: State,
    ) {
        forEachBox(source, udta.bodyStart, udta.end) { box ->
            when (box.type) {
                in LOCATION_BOXES -> state.locationEntries.add("udta:${box.type}")
                in DEVICE_BOXES -> state.deviceEntries.add("udta:${box.type}")
                "meta" -> scanMeta(source, box, state)
            }
            true
        }
    }

    /**
     * `meta` is a full box (four bytes of version and flags) in ISO files but
     * a plain container in QuickTime files. The first child tells which.
     */
    private fun scanMeta(
        source: ByteSource,
        meta: Box,
        state: State,
    ) {
        val probe = ByteArray(8)
        if (source.read(meta.bodyStart, probe, 8) < 8) return
        val childrenStart = if (fourCc(probe, 4) in META_CHILD_TYPES) meta.bodyStart else meta.bodyStart + 4
        forEachBox(source, childrenStart, meta.end) { box ->
            when (box.type) {
                "keys" -> {
                    readKeys(source, box, state)
                }

                "ilst" -> {
                    forEachBox(source, box.bodyStart, box.end) { item ->
                        when (item.type) {
                            in LOCATION_BOXES -> state.locationEntries.add("ilst:${item.type}")
                            in DEVICE_BOXES -> state.deviceEntries.add("ilst:${item.type}")
                        }
                        true
                    }
                }
            }
            true
        }
    }

    private fun readKeys(
        source: ByteSource,
        keys: Box,
        state: State,
    ) {
        if (keys.bodySize < 8 || keys.bodySize > MAX_SMALL_BOX_BYTES) return
        val length = keys.bodySize.toInt()
        val bytes = ByteArray(length)
        if (source.read(keys.bodyStart, bytes, length) < length) return
        val count = uint32(bytes, 4)
        var offset = 8
        var index = 0L
        while (index < count && offset + 8 <= length) {
            val entrySize = uint32(bytes, offset)
            if (entrySize < 8 || offset + entrySize > length) break
            val key = String(bytes, offset + 8, (entrySize - 8).toInt(), StandardCharsets.UTF_8)
            when {
                isLocationKey(key) -> state.locationEntries.add("keys:$key")
                isDeviceKey(key) -> state.deviceEntries.add("keys:$key")
            }
            offset += entrySize.toInt()
            index++
        }
    }

    private fun scanTrack(
        source: ByteSource,
        trak: Box,
        state: State,
    ) {
        var handler: String? = null
        var timescale = 0L
        var duration = 0L
        var sampleCount = 0L
        var sampleBytes = 0L
        forEachBox(source, trak.bodyStart, trak.end) { level1 ->
            if (level1.type != "mdia") return@forEachBox true
            forEachBox(source, level1.bodyStart, level1.end) { mdia ->
                when (mdia.type) {
                    "mdhd" -> {
                        val bytes = ByteArray(36)
                        val read = source.read(mdia.bodyStart, bytes, minOf(36L, mdia.bodySize).toInt())
                        if (read >= 20 && bytes[0].toInt() == 0) {
                            timescale = uint32(bytes, 12)
                            duration = uint32(bytes, 16)
                        } else if (read >= 32 && bytes[0].toInt() == 1) {
                            timescale = uint32(bytes, 20)
                            duration = uint64(bytes, 24)
                        }
                    }

                    "hdlr" -> {
                        val bytes = ByteArray(12)
                        if (source.read(mdia.bodyStart, bytes, 12) == 12) handler = fourCc(bytes, 8)
                    }

                    "minf" -> {
                        forEachBox(source, mdia.bodyStart, mdia.end) { minf ->
                            if (minf.type == "stbl") {
                                forEachBox(source, minf.bodyStart, minf.end) { stbl ->
                                    when (stbl.type) {
                                        "stsz" -> {
                                            readSampleSizes(source, stbl)?.let { (count, total) ->
                                                sampleCount = count
                                                sampleBytes = total
                                            }
                                        }

                                        "stz2" -> {
                                            readCompactSampleSizes(source, stbl)?.let { (count, total) ->
                                                sampleCount = count
                                                sampleBytes = total
                                            }
                                        }
                                    }
                                    true
                                }
                            }
                            true
                        }
                    }
                }
                true
            }
            true
        }
        val type = handler ?: return
        state.tracks.add(TrackSampleStats(type, sampleCount, sampleBytes, timescale, duration))
    }

    /** Returns the sample count and the sum of all sample sizes of an `stsz` box. */
    private fun readSampleSizes(
        source: ByteSource,
        stsz: Box,
    ): Pair<Long, Long>? {
        val header = ByteArray(12)
        if (stsz.bodySize < 12 || source.read(stsz.bodyStart, header, 12) < 12) return null
        val uniformSize = uint32(header, 4)
        val count = uint32(header, 8)
        if (uniformSize != 0L) return count to uniformSize * count
        val tableBytes = count * 4L
        if (tableBytes > stsz.bodySize - 12) return null
        var total = 0L
        var position = stsz.bodyStart + 12
        var remaining = tableBytes
        val chunk = ByteArray(TABLE_CHUNK_BYTES)
        while (remaining > 0) {
            val length = minOf(remaining, chunk.size.toLong()).toInt()
            if (source.read(position, chunk, length) < length) return null
            var offset = 0
            while (offset < length) {
                total += uint32(chunk, offset)
                offset += 4
            }
            position += length
            remaining -= length
        }
        return count to total
    }

    /** As [readSampleSizes], for the compact `stz2` variant. */
    private fun readCompactSampleSizes(
        source: ByteSource,
        stz2: Box,
    ): Pair<Long, Long>? {
        val header = ByteArray(12)
        if (stz2.bodySize < 12 || source.read(stz2.bodyStart, header, 12) < 12) return null
        val fieldSize = header[7].toInt() and 0xFF
        val count = uint32(header, 8)
        val tableBytes =
            when (fieldSize) {
                4 -> (count + 1) / 2
                8 -> count
                16 -> count * 2
                else -> return null
            }
        if (tableBytes > stz2.bodySize - 12 || tableBytes > MAX_SMALL_BOX_BYTES * 16L) return null
        val table = ByteArray(tableBytes.toInt())
        if (source.read(stz2.bodyStart + 12, table, table.size) < table.size) return null
        var total = 0L
        for (i in 0 until count.toInt()) {
            total +=
                when (fieldSize) {
                    4 -> {
                        val byte = table[i / 2].toInt() and 0xFF
                        (if (i % 2 == 0) byte shr 4 else byte and 0x0F).toLong()
                    }

                    8 -> {
                        (table[i].toInt() and 0xFF).toLong()
                    }

                    else -> {
                        (((table[i * 2].toInt() and 0xFF) shl 8) or (table[i * 2 + 1].toInt() and 0xFF)).toLong()
                    }
                }
        }
        return count to total
    }

    private fun isXmpUuid(
        source: ByteSource,
        box: Box,
    ): Boolean {
        if (box.bodySize < 16) return false
        val bytes = ByteArray(16)
        return source.read(box.bodyStart, bytes, 16) == 16 && bytes.contentEquals(XMP_UUID)
    }

    /**
     * Calls [visit] for each box between [start] and [end] until it returns
     * false, the data ends, or a header is malformed.
     */
    private inline fun forEachBox(
        source: ByteSource,
        start: Long,
        end: Long,
        visit: (Box) -> Boolean,
    ) {
        val limit = minOf(end, source.size)
        val header = ByteArray(16)
        var position = start
        var visited = 0
        while (position + 8 <= limit && visited < MAX_BOXES_PER_LEVEL) {
            if (source.read(position, header, 8) < 8) return
            var size = uint32(header, 0)
            val type = fourCc(header, 4)
            var headerSize = 8
            if (size == 1L) {
                if (source.read(position + 8, header, 8) < 8) return
                size = uint64(header, 0)
                headerSize = 16
            } else if (size == 0L) {
                size = limit - position // The box extends to the end of its parent.
            }
            if (size < headerSize) return
            // A box that claims to be longer than its parent is truncated; clamp
            // it so that its position is still recorded.
            val boxEnd = minOf(position + size, limit)
            if (!visit(Box(type, position, headerSize, boxEnd, position + size))) return
            if (boxEnd <= position) return
            position = position + size
            visited++
        }
    }

    private fun fourCc(
        bytes: ByteArray,
        offset: Int,
    ): String = String(bytes, offset, 4, StandardCharsets.ISO_8859_1)

    private fun uint32(
        bytes: ByteArray,
        offset: Int,
    ): Long =
        ((bytes[offset].toLong() and 0xFF) shl 24) or
            ((bytes[offset + 1].toLong() and 0xFF) shl 16) or
            ((bytes[offset + 2].toLong() and 0xFF) shl 8) or
            (bytes[offset + 3].toLong() and 0xFF)

    private fun uint64(
        bytes: ByteArray,
        offset: Int,
    ): Long = (uint32(bytes, offset) shl 32) or uint32(bytes, offset + 4)
}
