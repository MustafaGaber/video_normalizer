package com.kidgenix.video_normalizer

import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.EOFException
import java.io.File
import java.io.RandomAccessFile
import java.nio.Buffer
import java.nio.ByteBuffer
import java.nio.channels.FileChannel

/** The file's layout is not one [FastStartRelocator] understands; nothing was changed. */
internal class FastStartUnsupportedException(
    val reason: String,
) : Exception(reason)

/**
 * Moves the `moov` box of an MP4 file in front of its media data, in place,
 * so that a player can start before it has downloaded the whole file
 * ("fast start"):
 *
 * ```
 * [ftyp] [free…] [mdat] [moov] [free…]   becomes   [ftyp] [moov'] [mdat]
 * ```
 *
 * `moov'` is `moov` with every chunk offset (`stco`, `co64`) shifted by the
 * distance the media data moved. Nothing else in the file is interpreted or
 * changed; the media data is moved block by block and is never held in
 * memory as a whole. Only the index is, and that is just under one kilobyte
 * per second of video.
 *
 * Why the plugin does this itself: Media3's MP4 muxer can put the index first
 * only when it fits into a fixed 400 000 byte reservation, which is enough
 * for roughly seven minutes of 30 fps video with audio. Anything longer gets
 * the index at the end, and every shorter file carries the unused rest of
 * the reservation. See DECISIONS.md, D-039.
 *
 * Usage: [open], then call [step] until it returns true, then [close]. The
 * work is split into steps so that the caller's thread can serve a
 * cancellation between them. If the process dies half-way the file is
 * unusable, so this must only ever run on a temporary file.
 */
internal class FastStartRelocator private constructor(
    private val file: RandomAccessFile,
    private val channel: FileChannel,
    private val newMoov: ByteArray,
    private val moovPosition: Long,
    private val mediaStart: Long,
    private val mediaSize: Long,
    private val shift: Long,
) : Closeable {
    private val block = ByteBuffer.allocateDirect(BLOCK_BYTES)
    private var finished = false

    /** The number of media bytes that have to be moved. */
    val totalBytes: Long get() = mediaSize

    /** The number of media bytes moved so far. */
    var movedBytes: Long = if (shift == 0L) mediaSize else 0L
        private set

    /** The size of the index that is written in front of the media data. */
    val indexBytes: Int get() = newMoov.size

    /**
     * Moves up to [maxBytes] of media data and, once all of it is in place,
     * writes the index. Returns true when the file is complete.
     */
    fun step(maxBytes: Long = STEP_BYTES): Boolean {
        if (finished) return true
        var budget = maxBytes
        while (movedBytes < mediaSize && budget > 0) {
            val count = minOf(BLOCK_BYTES.toLong(), mediaSize - movedBytes).toInt()
            // Moving towards the end starts at the tail and moving towards the
            // start starts at the head, so no block is overwritten before it
            // has been read.
            val from =
                if (shift > 0) {
                    mediaStart + mediaSize - movedBytes - count
                } else {
                    mediaStart + movedBytes
                }
            block.expect(count)
            readFully(block, from)
            block.rewindForReading()
            writeFully(block, from + shift)
            movedBytes += count
            budget -= count
        }
        if (movedBytes < mediaSize) return false

        writeFully(ByteBuffer.wrap(newMoov), moovPosition)
        channel.truncate(moovPosition + newMoov.size + mediaSize)
        channel.force(true)
        finished = true
        return true
    }

    override fun close() {
        try {
            channel.close()
        } finally {
            file.close()
        }
    }

    private fun readFully(
        buffer: ByteBuffer,
        position: Long,
    ) {
        var at = position
        while (buffer.hasRemaining()) {
            val read = channel.read(buffer, at)
            if (read < 0) throw EOFException("Unexpected end of file at $at")
            at += read
        }
    }

    private fun writeFully(
        buffer: ByteBuffer,
        position: Long,
    ) {
        var at = position
        while (buffer.hasRemaining()) {
            at += channel.write(buffer, at)
        }
    }

    private data class Box(
        val type: String,
        val start: Long,
        val size: Long,
        val headerSize: Int,
    ) {
        val end: Long get() = start + size
    }

    /** A 32-bit chunk offset would overflow; the table has to become `co64`. */
    internal class NeedsWideOffsets : Exception()

    internal companion object {
        /** The size of one read/write block. */
        const val BLOCK_BYTES = 1 shl 20

        /** How much [step] moves by default before it returns. */
        const val STEP_BYTES = 16L shl 20

        /** An index larger than this is not believed. */
        const val MAX_INDEX_BYTES = 256L shl 20

        private val PADDING_BOXES = setOf("free", "skip", "wide")
        private val CONTAINER_BOXES = setOf("moov", "trak", "mdia", "minf", "stbl")
        private const val MAX_UINT32 = 0xFFFFFFFFL

        /**
         * Prepares the relocation of [target].
         *
         * Returns null when the index already precedes the media data.
         *
         * @throws FastStartUnsupportedException when the file is not a plain,
         *   unfragmented MP4 with one `moov` and one `mdat`. The file is
         *   untouched in that case.
         */
        fun open(target: File): FastStartRelocator? {
            val file = RandomAccessFile(target, "rw")
            try {
                val channel = file.channel
                val boxes = readTopLevelBoxes(channel)
                if (boxes.isEmpty() || boxes.first().type != "ftyp") {
                    throw FastStartUnsupportedException("the file does not start with an ftyp box")
                }
                val moov = boxes.singleOrNull { it.type == "moov" }
                val mdat = boxes.singleOrNull { it.type == "mdat" }
                if (moov == null || mdat == null) {
                    val found = boxes.joinToString(" ") { it.type }
                    throw FastStartUnsupportedException("expected exactly one moov and one mdat box, found: $found")
                }
                val other = boxes.firstOrNull { it !== boxes.first() && it !== moov && it !== mdat && it.type !in PADDING_BOXES }
                if (other != null) {
                    throw FastStartUnsupportedException("unexpected top-level box '${other.type}'")
                }
                if (moov.start < mdat.start) {
                    file.close()
                    return null
                }
                if (moov.headerSize != 8 || moov.size > MAX_INDEX_BYTES) {
                    throw FastStartUnsupportedException("the moov box has an unusual size (${moov.size} bytes)")
                }

                val oldMoov = ByteArray(moov.size.toInt())
                val buffer = ByteBuffer.wrap(oldMoov)
                var at = moov.start
                while (buffer.hasRemaining()) {
                    val read = channel.read(buffer, at)
                    if (read < 0) throw FastStartUnsupportedException("the moov box is incomplete")
                    at += read
                }

                val moovPosition = boxes.first().end
                val media = (mdat.start + mdat.headerSize) until mdat.end
                var shift = moovPosition + oldMoov.size - mdat.start
                val newMoov =
                    try {
                        shiftChunkOffsets(oldMoov, shift, widen = false, media)
                    } catch (_: NeedsWideOffsets) {
                        // Every 32-bit entry grows by four bytes, and the media
                        // data moves that much further.
                        shift += 4L * countNarrowOffsets(oldMoov)
                        shiftChunkOffsets(oldMoov, shift, widen = true, media)
                    }
                check(moovPosition + newMoov.size - mdat.start == shift) { "The rewritten index has an unexpected size." }
                return FastStartRelocator(file, channel, newMoov, moovPosition, mdat.start, mdat.size, shift)
            } catch (throwable: Throwable) {
                file.close()
                throw throwable
            }
        }

        /**
         * Returns a copy of [moov], a complete `moov` box, in which every chunk
         * offset is larger by [shift]. With [widen], 32-bit tables are written
         * as 64-bit ones.
         *
         * @param media the byte range the offsets must point into; an offset
         *   outside of it means the file is not what it seems, and nothing is
         *   rewritten.
         */
        fun shiftChunkOffsets(
            moov: ByteArray,
            shift: Long,
            widen: Boolean,
            media: LongRange? = null,
        ): ByteArray {
            val out = ByteArrayOutputStream(moov.size + 64)
            rewriteBoxes(moov, 0, moov.size, out, shift, widen, media)
            return out.toByteArray()
        }

        /** The number of entries in all 32-bit chunk offset tables of [moov]. */
        fun countNarrowOffsets(moov: ByteArray): Long {
            var count = 0L
            walk(moov, 0, moov.size) { type, payloadStart, _ ->
                if (type == "stco") count += readUInt32(moov, payloadStart + 4)
            }
            return count
        }

        private fun rewriteBoxes(
            source: ByteArray,
            start: Int,
            end: Int,
            out: ByteArrayOutputStream,
            shift: Long,
            widen: Boolean,
            media: LongRange?,
        ) {
            forEachBox(source, start, end) { type, boxStart, payloadStart, boxEnd ->
                when (type) {
                    in CONTAINER_BOXES -> {
                        val children = ByteArrayOutputStream(boxEnd - payloadStart + 64)
                        rewriteBoxes(source, payloadStart, boxEnd, children, shift, widen, media)
                        writeHeader(out, type, children.size())
                        children.writeTo(out)
                    }

                    "stco", "co64" -> {
                        writeChunkOffsets(source, type, payloadStart, boxEnd, out, shift, widen, media)
                    }

                    else -> {
                        out.write(source, boxStart, boxEnd - boxStart)
                    }
                }
            }
        }

        private fun writeChunkOffsets(
            source: ByteArray,
            type: String,
            payloadStart: Int,
            boxEnd: Int,
            out: ByteArrayOutputStream,
            shift: Long,
            widen: Boolean,
            media: LongRange?,
        ) {
            val wideIn = type == "co64"
            val entrySize = if (wideIn) 8 else 4
            if (boxEnd - payloadStart < 8) throw FastStartUnsupportedException("a $type box is too short")
            val count = readUInt32(source, payloadStart + 4)
            if (count * entrySize != (boxEnd - payloadStart - 8).toLong()) {
                throw FastStartUnsupportedException("a $type box does not match its entry count")
            }
            val wideOut = wideIn || widen
            val payload = ByteBuffer.allocate(8 + count.toInt() * (if (wideOut) 8 else 4))
            payload.put(source, payloadStart, 8) // version, flags, entry count
            var at = payloadStart + 8
            repeat(count.toInt()) {
                val offset = if (wideIn) readInt64(source, at) else readUInt32(source, at)
                at += entrySize
                if (media != null && offset !in media) {
                    throw FastStartUnsupportedException("a chunk offset ($offset) points outside the media data")
                }
                val moved = offset + shift
                if (moved < 0) throw FastStartUnsupportedException("a chunk offset would become negative")
                if (wideOut) {
                    payload.putLong(moved)
                } else {
                    if (moved > MAX_UINT32) throw NeedsWideOffsets()
                    payload.putInt(moved.toInt())
                }
            }
            writeHeader(out, if (wideOut) "co64" else "stco", payload.capacity())
            out.write(payload.array())
        }

        private fun writeHeader(
            out: ByteArrayOutputStream,
            type: String,
            payloadSize: Int,
        ) {
            val header = ByteBuffer.allocate(8)
            header.putInt(payloadSize + 8)
            header.put(type.toByteArray(Charsets.ISO_8859_1))
            out.write(header.array())
        }

        /** Calls [visit] for every box below the containers that lead to the sample tables. */
        private fun walk(
            source: ByteArray,
            start: Int,
            end: Int,
            visit: (type: String, payloadStart: Int, boxEnd: Int) -> Unit,
        ) {
            forEachBox(source, start, end) { type, _, payloadStart, boxEnd ->
                if (type in CONTAINER_BOXES) {
                    walk(source, payloadStart, boxEnd, visit)
                } else {
                    visit(type, payloadStart, boxEnd)
                }
            }
        }

        private inline fun forEachBox(
            source: ByteArray,
            start: Int,
            end: Int,
            visit: (type: String, boxStart: Int, payloadStart: Int, boxEnd: Int) -> Unit,
        ) {
            var at = start
            while (at < end) {
                if (end - at < 8) throw FastStartUnsupportedException("the moov box is malformed")
                var size = readUInt32(source, at)
                val type = String(source, at + 4, 4, Charsets.ISO_8859_1)
                var headerSize = 8
                if (size == 1L) {
                    if (end - at < 16) throw FastStartUnsupportedException("the moov box is malformed")
                    size = readInt64(source, at + 8)
                    headerSize = 16
                } else if (size == 0L) {
                    size = (end - at).toLong()
                }
                if (size < headerSize || size > end - at) {
                    throw FastStartUnsupportedException("the box '$type' inside moov has an invalid size")
                }
                val boxEnd = at + size.toInt()
                visit(type, at, at + headerSize, boxEnd)
                at = boxEnd
            }
        }

        private fun readTopLevelBoxes(channel: FileChannel): List<Box> {
            val length = channel.size()
            val boxes = ArrayList<Box>()
            val header = ByteBuffer.allocate(16)
            var at = 0L
            while (at < length) {
                if (length - at < 8) throw FastStartUnsupportedException("there are stray bytes after the last box")
                header.expect(8)
                readHeader(channel, header, at)
                var size = header.getInt(0).toLong() and MAX_UINT32
                val type = String(header.array(), 4, 4, Charsets.ISO_8859_1)
                var headerSize = 8
                if (size == 1L) {
                    if (length - at < 16) throw FastStartUnsupportedException("the box '$type' is incomplete")
                    header.expect(16)
                    readHeader(channel, header, at)
                    size = header.getLong(8)
                    headerSize = 16
                } else if (size == 0L) {
                    size = length - at
                }
                if (size < headerSize || size > length - at) {
                    throw FastStartUnsupportedException("the box '$type' has an invalid size")
                }
                boxes.add(Box(type, at, size, headerSize))
                at += size
            }
            return boxes
        }

        private fun readHeader(
            channel: FileChannel,
            buffer: ByteBuffer,
            position: Long,
        ) {
            var at = position
            while (buffer.hasRemaining()) {
                val read = channel.read(buffer, at)
                if (read < 0) throw FastStartUnsupportedException("the file ends inside a box header")
                at += read
            }
        }

        // These two are declared on Buffer on purpose. Newer Android versions
        // add overloads of clear(), limit() and flip() that return ByteBuffer;
        // code that binds to those crashes with NoSuchMethodError on the older
        // versions this plugin supports.
        private fun Buffer.expect(byteCount: Int) {
            clear()
            limit(byteCount)
        }

        private fun Buffer.rewindForReading() {
            flip()
        }

        private fun readUInt32(
            source: ByteArray,
            at: Int,
        ): Long =
            ((source[at].toLong() and 0xFF) shl 24) or
                ((source[at + 1].toLong() and 0xFF) shl 16) or
                ((source[at + 2].toLong() and 0xFF) shl 8) or
                (source[at + 3].toLong() and 0xFF)

        private fun readInt64(
            source: ByteArray,
            at: Int,
        ): Long = (readUInt32(source, at) shl 32) or readUInt32(source, at + 4)
    }
}
