#include <pspaudio.h>
#include <stdatomic.h>
#include <tremor/ivorbisfile.h>

enum { MUSIC = 0, AMBIENCE = 1, FANFARE = 2, EFFECT_FIRST = 3, VOICES = 7,
       BUFFER_FRAMES = 1024, OUTPUT_RATE = 44100 };

typedef struct {
    SceUID thread;
    _Atomic unsigned active;
    _Atomic unsigned stop;
    _Atomic unsigned position;
    _Atomic unsigned fade_ms;
    char path[512];
    unsigned volume;
    unsigned loop;
} AudioVoice;

static AudioVoice voices[VOICES];

#include "music-mp3.inc"

typedef struct {
    ogg_int16_t pcm[BUFFER_FRAMES * 2];
    unsigned offset;
    unsigned length;
    unsigned channels;
} OggBuffer;

static int decode_frame(OggVorbis_File *file, OggBuffer *buffer, int looping)
{
    if (buffer->offset < buffer->length)
        return 1;
    int bitstream = 0;
    long bytes = ov_read(file, (char *)buffer->pcm, sizeof(buffer->pcm), &bitstream);
    if (bytes == 0 && looping && ov_raw_seek(file, 0) == 0)
        bytes = ov_read(file, (char *)buffer->pcm, sizeof(buffer->pcm), &bitstream);
    if (bytes <= 0)
        return 0;
    buffer->length = (unsigned)bytes / (2 * buffer->channels);
    buffer->offset = 0;
    return buffer->length != 0;
}

static int audio_worker(SceSize args, void *argument)
{
    if (args != sizeof(AudioVoice *))
        return -1;
    AudioVoice *voice = *(AudioVoice **)argument;
    if (voice == &voices[MUSIC] && firmware_music(voice)) goto finished;
    FILE *fp = fopen(voice->path, "rb");
    if (!fp)
        goto finished;

    OggVorbis_File file;
    if (ov_open(fp, &file, NULL, 0) < 0) {
        fclose(fp);
        goto finished;
    }
    vorbis_info *format = ov_info(&file, -1);
    if (!format || format->channels < 1 || format->channels > 2 ||
        format->rate < 1 || format->rate > 192000)
        goto close_stream;

    if (atomic_load(&voice->position))
        ov_time_seek(&file, atomic_load(&voice->position));
    int channel = sceAudioChReserve(PSP_AUDIO_NEXT_CHANNEL, BUFFER_FRAMES, PSP_AUDIO_FORMAT_STEREO);
    if (channel < 0)
        goto close_stream;

    OggBuffer input = {.channels = (unsigned)format->channels};
    short buffers[2][BUFFER_FRAMES * 2] __attribute__((aligned(64)));
    unsigned next_buffer = 0;
    unsigned phase = 0;
    unsigned rate = (unsigned)format->rate;
    uint64_t fade_start = 0;
    while (!atomic_load(&voice->stop)) {
        unsigned volume = voice->volume;
        unsigned fade_ms = atomic_load(&voice->fade_ms);
        if (fade_ms) {
            uint64_t now = sceKernelGetSystemTimeWide();
            if (!fade_start) fade_start = now;
            unsigned elapsed_ms = (unsigned)((now - fade_start) / 1000);
            if (elapsed_ms >= fade_ms) break;
            volume = volume * (fade_ms - elapsed_ms) / fade_ms;
        }

        short *output = buffers[next_buffer];
        unsigned count = 0;
        for (; count < BUFFER_FRAMES; ++count) {
            if (!decode_frame(&file, &input, voice->loop))
                break;
            const short *sample = input.pcm + input.offset * input.channels;
            output[count * 2] = sample[0];
            output[count * 2 + 1] = sample[input.channels - 1];
            phase += rate;
            while (phase >= OUTPUT_RATE) {
                ++input.offset;
                phase -= OUTPUT_RATE;
                if (phase >= OUTPUT_RATE && !decode_frame(&file, &input, voice->loop))
                    break;
            }
        }
        if (!count)
            break;
        if (count < BUFFER_FRAMES)
            memset(output + 2 * count, 0, (BUFFER_FRAMES - count) * 4);
        if (sceAudioOutputPannedBlocking(channel, volume, volume, output) < 0)
            break;
        next_buffer ^= 1;
        ogg_int64_t time = ov_time_tell(&file);
        if (time >= 0)
            atomic_store(&voice->position, (unsigned)time);
        if (count < BUFFER_FRAMES)
            break;
    }
    sceAudioChRelease(channel);
close_stream:
    ov_clear(&file);
finished:
    atomic_store(&voice->active, 0);
    return 0;
}

static void stop_voice(AudioVoice *voice, unsigned fade)
{
    if (voice->thread <= 0)
        return;
    if (fade && atomic_load(&voice->active)) {
        atomic_store(&voice->fade_ms, fade);
        return;
    }
    atomic_store(&voice->stop, 1);
    sceKernelWaitThreadEnd(voice->thread, NULL);
    sceKernelDeleteThread(voice->thread);
    voice->thread = 0;
}

static VALUE start_voice(int channel, VALUE path, VALUE volume, unsigned start_ms)
{
    const char *name = StringValueCStr(path);
    int gain = NUM2INT(volume);
    AudioVoice *voice = &voices[channel];
    if (strlen(name) >= sizeof(voice->path) || (channel != MUSIC && strcasecmp(name + (strlen(name) < 4 ? 0 : strlen(name) - 4), ".ogg")))
        return Qfalse;
    stop_voice(voice, 0);
    strcpy(voice->path, name);
    voice->volume = (gain < 0 ? 0 : gain > 100 ? 100 : gain) * PSP_AUDIO_VOLUME_MAX / 100;
    voice->loop = channel == MUSIC || channel == AMBIENCE;
    atomic_store(&voice->stop, 0);
    atomic_store(&voice->fade_ms, 0);
    atomic_store(&voice->position, start_ms);
    atomic_store(&voice->active, 1);
    voice->thread = sceKernelCreateThread("Vitro Ogg", audio_worker, 0x18, 64 * 1024, 0, NULL);
    if (voice->thread > 0 && sceKernelStartThread(voice->thread, sizeof(voice), &voice) == 0)
        return Qtrue;
    if (voice->thread > 0)
        sceKernelDeleteThread(voice->thread);
    voice->thread = 0;
    atomic_store(&voice->active, 0);
    return Qfalse;
}

static VALUE play_music(VALUE self, VALUE path, VALUE volume, VALUE position)
{
    (void)self;
    return start_voice(MUSIC, path, volume, NUM2UINT(position));
}

static VALUE stop_music(VALUE self, VALUE fade)
{
    (void)self;
    stop_voice(&voices[MUSIC], NUM2UINT(fade));
    return Qnil;
}

static VALUE music_position(VALUE self)
{
    (void)self;
    return UINT2NUM(atomic_load(&voices[MUSIC].position));
}

static VALUE play_effect(VALUE self, VALUE path, VALUE volume, VALUE category)
{
    (void)self;
    int kind = NUM2INT(category);
    if (kind == 0 || kind == 1)
        return start_voice(AMBIENCE + kind, path, volume, 0);
    for (int channel = EFFECT_FIRST; channel < VOICES; ++channel)
        if (!atomic_load(&voices[channel].active))
            return start_voice(channel, path, volume, 0);
    return Qfalse;
}

static VALUE stop_effect(VALUE self, VALUE category, VALUE fade)
{
    (void)self;
    int kind = NUM2INT(category);
    unsigned ms = NUM2UINT(fade);
    if (kind == 0 || kind == 1)
        stop_voice(&voices[AMBIENCE + kind], ms);
    else
        for (int channel = EFFECT_FIRST; channel < VOICES; ++channel)
            stop_voice(&voices[channel], ms);
    return Qnil;
}

static void init_audio(void)
{
    sceUtilityLoadModule(PSP_MODULE_AV_AVCODEC);
    sceUtilityLoadModule(PSP_MODULE_AV_MP3);
    mp3_ready = sceMp3InitResource() >= 0;
    checkpoint(mp3_ready ? "Firmware MP3 initialized" : "Firmware MP3 unavailable");
    VALUE mod = rb_define_module("PSPAudio");
    rb_define_singleton_method(mod, "play_music", play_music, 3);
    rb_define_singleton_method(mod, "stop_music", stop_music, 1);
    rb_define_singleton_method(mod, "music_position", music_position, 0);
    rb_define_singleton_method(mod, "play_effect", play_effect, 3);
    rb_define_singleton_method(mod, "stop_effect", stop_effect, 2);
}
