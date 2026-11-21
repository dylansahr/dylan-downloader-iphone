#ifndef KIMIKO_AUDIO_CODECS_H
#define KIMIKO_AUDIO_CODECS_H

#include <stddef.h>

typedef struct KimikoAudioEncoder KimikoAudioEncoder;

/* Output uses mono or interleaved stereo float PCM in [-1, 1]. */
KimikoAudioEncoder *kimiko_encoder_open(const char *path, int vorbis, int rate, int channels,
                                        const char *title, const char *artist,
                                        const unsigned char *jpeg, size_t jpeg_size, const char *ogg_picture);
int kimiko_encoder_write(KimikoAudioEncoder *encoder, const float *samples, int frames);
int kimiko_encoder_finish(KimikoAudioEncoder *encoder);
void kimiko_encoder_close(KimikoAudioEncoder *encoder);

#endif
