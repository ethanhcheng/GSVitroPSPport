#include <pspmp3.h>
#include <psputility_modules.h>

/* One background music voice owns these buffers until stop_voice joins it. */
static unsigned char mp3_input[32768] __attribute__((aligned(64)));
static unsigned char mp3_pcm[9216] __attribute__((aligned(64)));
static short music_output[2][4608] __attribute__((aligned(64)));
static int mp3_ready;

static int feed_mp3(FILE *file, int handle)
{
    unsigned char *target;
    SceInt32 capacity, offset;
    if (sceMp3GetInfoToAddStreamData(handle, &target, &capacity, &offset) < 0 ||
        capacity < 0 || offset < 0 || fseek(file, offset, SEEK_SET) != 0)
        return -1;
    size_t count = fread(target, 1, capacity, file);
    if (ferror(file)) return -1;
    return count ? sceMp3NotifyAddStreamData(handle, count) : 0;
}

static int firmware_music(AudioVoice *voice)
{
    const char *relative = voice->path;
    if (strncmp(relative, GAME_DIR, strlen(GAME_DIR)) == 0) relative += strlen(GAME_DIR);
    if (strncmp(relative, "./", 2) == 0) relative += 2;
    if (!mp3_ready || strncasecmp(relative, "Audio/BGM/", 10)) return 0;
    char path[600];
    snprintf(path, sizeof(path), GAME_DIR "AudioPSP/%s.mp3", relative + 6);
    FILE *file = fopen(path, "rb");
    if (!file) {
        checkpoint("Firmware MP3 companion missing; trying original");
        return 0;
    }
    int handle = -1, channel = -1, played = 0, faded_out = 0;
    if (fseek(file, 0, SEEK_END)) goto done;
    long size = ftell(file);
    if (size <= 0) goto done;
    SceMp3InitArg init = {0};
    init.mp3StreamEnd = size;
    init.mp3Buf = mp3_input;
    init.mp3BufSize = sizeof(mp3_input);
    init.pcmBuf = mp3_pcm;
    init.pcmBufSize = sizeof(mp3_pcm);
    handle = sceMp3ReserveMp3Handle(&init);
    if (handle < 0 || feed_mp3(file, handle) < 0 || sceMp3Init(handle) < 0 ||
        sceMp3GetSamplingRate(handle) != OUTPUT_RATE || sceMp3GetMp3ChannelNum(handle) != 2)
        goto done;
    if (sceMp3SetLoopNum(handle, -1) < 0) goto done;
    unsigned start = atomic_load(&voice->position);
    if (start && sceMp3ResetPlayPositionByFrame(handle, (uint64_t)start * OUTPUT_RATE / 1152000) < 0)
        goto done;
    uint64_t fade_start = 0;
    int previous_frames = 0, buffer = 0, reported_signal = 0;
    while (!atomic_load(&voice->stop)) {
        int needed = sceMp3CheckStreamDataNeeded(handle);
        if (needed < 0 || (needed && feed_mp3(file, handle) < 0)) break;
        short *samples = NULL;
        int bytes = sceMp3Decode(handle, &samples);
        if (bytes <= 0 || !samples || bytes % 4) break;
        int frames = bytes / 4;
        if (frames != previous_frames) {
            if (channel >= 0) sceAudioChRelease(channel);
            channel = sceAudioChReserve(PSP_AUDIO_NEXT_CHANNEL, frames, PSP_AUDIO_FORMAT_STEREO);
            if (channel < 0) break;
            previous_frames = frames;
        }
        unsigned volume = voice->volume;
        unsigned fade = atomic_load(&voice->fade_ms);
        if (fade) {
            uint64_t now = sceKernelGetSystemTimeWide();
            if (!fade_start) fade_start = now;
            unsigned elapsed = (now - fade_start) / 1000;
            if (elapsed >= fade) { faded_out = 1; break; }
            volume = volume * (fade - elapsed) / fade;
        }
        if ((size_t)bytes > sizeof(music_output[0])) break;
        memcpy(music_output[buffer], samples, bytes);
        sceKernelDcacheWritebackRange(music_output[buffer], bytes);
        int result = sceAudioOutputPannedBlocking(channel, volume, volume, music_output[buffer]);
        if (result >= 0 && !reported_signal && volume) {
            for (int i = 0; i < bytes / 2; ++i) {
                if (abs(music_output[buffer][i]) >= 256) {
                    checkpoint("Audio: non-silent PCM submitted to stereo channel");
                    reported_signal = 1;
                    break;
                }
            }
        }
        buffer ^= 1;
        if (result < 0) break;
        if (!played) {
            char message[180];
            snprintf(message, sizeof(message), "Firmware MP3 playing: %.118s (stereo, gain %u/%u)", relative, volume, (unsigned)PSP_AUDIO_VOLUME_MAX);
            checkpoint(message);
            played = 1;
        }
        int decoded = sceMp3GetSumDecodedSample(handle);
        if (decoded >= 0) atomic_store(&voice->position, (uint64_t)decoded * 1000 / OUTPUT_RATE);
    }
done:
    if (channel >= 0) sceAudioChRelease(channel);
    if (handle >= 0) sceMp3ReleaseMp3Handle(handle);
    fclose(file);
    if (faded_out || atomic_load(&voice->stop)) return 1;
    checkpoint(played ? "Firmware music interrupted; trying original" : "Firmware MP3 unavailable for track; trying original");
    return 0;
}
