package com.kidgenix.video_normalizer

import androidx.media3.common.Metadata
import androidx.media3.container.MdtaMetadataEntry
import androidx.media3.container.Mp4LocationData
import androidx.media3.container.XmpData
import androidx.media3.transformer.InAppMp4Muxer

/**
 * Decides which metadata entries reach the output file.
 *
 * Media3 carries the container metadata of the source over to the muxer and
 * gives this hook the complete set just before it is written, so removal
 * happens at write time and nothing has to be scrubbed from a finished file.
 *
 * When stripping is on, location entries and recording-device identifiers
 * are removed. Rotation, colour information and timestamps are kept.
 */
internal class MetadataFilter(
    private val stripLocationAndDevice: Boolean,
) : InAppMp4Muxer.MetadataProvider {
    override fun updateMetadataEntries(metadataEntries: MutableSet<Metadata.Entry>) {
        if (!stripLocationAndDevice) return
        val iterator = metadataEntries.iterator()
        while (iterator.hasNext()) {
            if (isIdentifying(iterator.next())) iterator.remove()
        }
    }

    companion object {
        /** Whether [entry] reveals a location or identifies the recording device. */
        fun isIdentifying(entry: Metadata.Entry): Boolean =
            when (entry) {
                is Mp4LocationData -> true

                // XMP packets routinely embed GPS coordinates and device details.
                is XmpData -> true

                is MdtaMetadataEntry -> Mp4BoxScanner.isLocationKey(entry.key) || Mp4BoxScanner.isDeviceKey(entry.key)

                else -> false
            }
    }
}
