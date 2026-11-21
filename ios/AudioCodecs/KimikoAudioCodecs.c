#include "KimikoAudioCodecs.h"
#include <lame/lame.h>
#include <ogg/ogg.h>
#include <vorbis/vorbisenc.h>
#include <stdio.h>
#include <stdlib.h>

struct KimikoAudioEncoder {
    FILE *file;
    int channels;
    lame_t lame;
    vorbis_info info;
    vorbis_dsp_state analysis;
    vorbis_block block;
    ogg_stream_state stream;
    int info_ready, analysis_ready, block_ready, stream_ready;
};

static int write_bytes(FILE *file, const void *bytes, size_t count) {
    return fwrite(bytes, 1, count, file) == count ? 0 : -1;
}

static int write_pages(KimikoAudioEncoder *encoder, int flush) {
    ogg_page page;
    int ready;
    while ((ready = flush ? ogg_stream_flush(&encoder->stream, &page) : ogg_stream_pageout(&encoder->stream, &page)) > 0) {
        if (write_bytes(encoder->file, page.header, (size_t)page.header_len) ||
            write_bytes(encoder->file, page.body, (size_t)page.body_len)) return -1;
    }
    return ready;
}

static int drain_vorbis(KimikoAudioEncoder *encoder) {
    int ready;
    while ((ready = vorbis_analysis_blockout(&encoder->analysis, &encoder->block)) == 1) {
        ogg_packet packet;
        if (vorbis_analysis(&encoder->block, NULL) || vorbis_bitrate_addblock(&encoder->block)) return -1;
        int packets;
        while ((packets = vorbis_bitrate_flushpacket(&encoder->analysis, &packet)) == 1) {
            if (ogg_stream_packetin(&encoder->stream, &packet) || write_pages(encoder, 0)) return -1;
        }
        if (packets < 0) return -1;
    }
    return ready;
}

void kimiko_encoder_close(KimikoAudioEncoder *encoder) {
    if (!encoder) return;
    if (encoder->file) fclose(encoder->file);
    if (encoder->lame) lame_close(encoder->lame);
    if (encoder->stream_ready) ogg_stream_clear(&encoder->stream);
    if (encoder->block_ready) vorbis_block_clear(&encoder->block);
    if (encoder->analysis_ready) vorbis_dsp_clear(&encoder->analysis);
    if (encoder->info_ready) vorbis_info_clear(&encoder->info);
    free(encoder);
}

KimikoAudioEncoder *kimiko_encoder_open(const char *path, int vorbis, int rate, int channels, const char *title,
                                       const char *artist, const unsigned char *jpeg, size_t jpeg_size,
                                       const char *ogg_picture) {
    if (rate < 8000 || rate > 192000 || (channels != 1 && channels != 2)) return NULL;
    KimikoAudioEncoder *encoder = calloc(1, sizeof(*encoder));
    if (!encoder) return NULL;
    encoder->channels = channels;
    encoder->file = fopen(path, "w+b");
    if (!encoder->file) goto fail;
    if (!vorbis) {
        encoder->lame = lame_init();
        if (!encoder->lame || lame_set_in_samplerate(encoder->lame, rate) ||
            lame_set_num_channels(encoder->lame, channels) ||
            lame_set_VBR(encoder->lame, vbr_default) || lame_set_VBR_quality(encoder->lame, 2.0f)) goto fail;
        id3tag_init(encoder->lame);
        id3tag_add_v2(encoder->lame);
        if (title) id3tag_set_title(encoder->lame, title);
        if (artist) id3tag_set_artist(encoder->lame, artist);
        if (jpeg && jpeg_size && id3tag_set_albumart(encoder->lame, (const char *)jpeg, jpeg_size)) goto fail;
        if (lame_init_params(encoder->lame) < 0) goto fail;
        return encoder;
    }

    vorbis_info_init(&encoder->info);
    encoder->info_ready = 1;
    if (vorbis_encode_init_vbr(&encoder->info, channels, rate, 0.6f) ||
        vorbis_analysis_init(&encoder->analysis, &encoder->info)) goto fail;
    encoder->analysis_ready = 1;
    if (vorbis_block_init(&encoder->analysis, &encoder->block)) goto fail;
    encoder->block_ready = 1;
    if (ogg_stream_init(&encoder->stream, 1)) goto fail;
    encoder->stream_ready = 1;
    vorbis_comment comment;
    vorbis_comment_init(&comment);
    if (title) vorbis_comment_add_tag(&comment, "TITLE", title);
    if (artist) vorbis_comment_add_tag(&comment, "ARTIST", artist);
    if (ogg_picture && *ogg_picture) vorbis_comment_add_tag(&comment, "METADATA_BLOCK_PICTURE", ogg_picture);
    ogg_packet header, tags, codec;
    int error = vorbis_analysis_headerout(&encoder->analysis, &comment, &header, &tags, &codec);
    if (!error) error = ogg_stream_packetin(&encoder->stream, &header) ||
        ogg_stream_packetin(&encoder->stream, &tags) || ogg_stream_packetin(&encoder->stream, &codec) ||
        write_pages(encoder, 1);
    vorbis_comment_clear(&comment);
    if (error) goto fail;
    return encoder;

fail:
    kimiko_encoder_close(encoder);
    return NULL;
}

int kimiko_encoder_write(KimikoAudioEncoder *encoder, const float *samples, int frames) {
    if (!encoder || !encoder->file || !samples || frames < 1 || frames > 8192) return -1;
    if (encoder->lame) {
        /* The first frame can include the complete ID3 artwork tag. */
        unsigned char bytes[18000 + LAME_MAXALBUMART + 4096];
        int size = encoder->channels == 2 ?
            lame_encode_buffer_interleaved_ieee_float(encoder->lame, samples, frames, bytes, sizeof(bytes)) :
            lame_encode_buffer_ieee_float(encoder->lame, samples, samples, frames, bytes, sizeof(bytes));
        return size < 0 ? -1 : write_bytes(encoder->file, bytes, (size_t)size);
    }
    float **planar = vorbis_analysis_buffer(&encoder->analysis, frames);
    if (!planar) return -1;
    for (int i = 0; i < frames; i++) {
        for (int c = 0; c < encoder->channels; c++) planar[c][i] = samples[i * encoder->channels + c];
    }
    return vorbis_analysis_wrote(&encoder->analysis, frames) || drain_vorbis(encoder) ? -1 : 0;
}

int kimiko_encoder_finish(KimikoAudioEncoder *encoder) {
    if (!encoder || !encoder->file) return -1;
    int error;
    if (encoder->lame) {
        unsigned char bytes[7200];
        int size = lame_encode_flush(encoder->lame, bytes, sizeof(bytes));
        error = size < 0 || write_bytes(encoder->file, bytes, (size_t)size) || fflush(encoder->file);
        if (!error) lame_mp3_tags_fid(encoder->lame, encoder->file);
    } else {
        error = vorbis_analysis_wrote(&encoder->analysis, 0) || drain_vorbis(encoder) || write_pages(encoder, 1);
    }
    if (ferror(encoder->file)) error = 1;
    if (fclose(encoder->file)) error = 1;
    encoder->file = NULL;
    return error ? -1 : 0;
}
