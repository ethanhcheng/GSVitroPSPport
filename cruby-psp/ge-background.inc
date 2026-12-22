#include <pspgu.h>

/* Aligned immutable texture staging, separate from Ruby's movable string storage. */
static unsigned char ge_texture[512 * 512] __attribute__((aligned(64)));
static uint32_t ge_palette[256] __attribute__((aligned(64)));
static unsigned int ge_list[512] __attribute__((aligned(16)));
static VALUE ge_pixels = Qnil, ge_colors = Qnil;
static int ge_opaque, ge_started;
static unsigned ge_backgrounds;

static int draw_ge_background(VALUE pixels, VALUE colors, int w, int h,
                              int left, int top, int right, int bottom, int start_x, int end_x)
{
    int thumbnail = w == 120 && h == 68;
    int movie = w == 256 && h == 192;
    int texture_size = thumbnail ? 128 : movie ? 256 : 512;
    if (!back_buffer || (!thumbnail && !movie && (w != 512 || h != 384)) || left < 0 || top < 0 ||
        right > 480 || bottom > 272 || !OBJ_FROZEN(pixels) || !OBJ_FROZEN(colors))
        return 0;
    if (ge_pixels != pixels || ge_colors != colors) {
        ge_pixels = pixels;
        ge_colors = colors;
        memcpy(ge_palette, RSTRING_PTR(colors), sizeof(ge_palette));
        const unsigned char *src = (const unsigned char *)RSTRING_PTR(pixels);
        for (int row = 0; row < h; ++row)
            memcpy(ge_texture + row * texture_size, src + row * w, w);
        ge_opaque = 1;
        for (int i = 0; i < w * h; ++i) {
            if ((ge_palette[src[i]] >> 24) != 255) {
                ge_opaque = 0;
                break;
            }
        }
        if (ge_opaque) {
            sceKernelDcacheWritebackRange(ge_texture, texture_size * h);
            sceKernelDcacheWritebackRange(ge_palette, sizeof(ge_palette));
        }
    }
    if (!ge_opaque) return 0;
    if (!ge_started) {
        sceGuInit();
        ge_started = 1;
    }
    sceGuStart(GU_DIRECT, ge_list);
    sceGuDrawBufferList(GU_PSM_8888, (void *)((uintptr_t)back_buffer - video_memory), FRAME_STRIDE);
    sceGuScissor(start_x, top, end_x, bottom);
    sceGuEnable(GU_SCISSOR_TEST);
    sceGuDisable(GU_DEPTH_TEST);
    sceGuDisable(GU_BLEND);
    sceGuEnable(GU_TEXTURE_2D);
    sceGuTexMode(GU_PSM_T8, 0, 0, GU_FALSE);
    sceGuClutMode(GU_PSM_8888, 0, 255, 0);
    sceGuClutLoad(32, ge_palette);
    sceGuTexImage(0, texture_size, texture_size, texture_size, ge_texture);
    sceGuTexFlush();
    sceGuTexFunc(GU_TFX_REPLACE, GU_TCC_RGBA);
    sceGuTexFilter(GU_NEAREST, GU_NEAREST);
    typedef struct { short u, v, x, y, z; } Vertex;
    Vertex *v = sceGuGetMemory(2 * sizeof(Vertex));
    v[0] = (Vertex){0, 0, left, top, 0};
    v[1] = (Vertex){w, h, right, bottom, 0};
    sceGuDrawArray(GU_SPRITES, GU_TEXTURE_16BIT | GU_VERTEX_16BIT | GU_TRANSFORM_2D, 2, NULL, v);
    sceGuFinish();
    sceGuSync(GU_SYNC_FINISH, GU_SYNC_WHAT_DONE);
    if (++ge_backgrounds == 1) checkpoint("GE: drew first opaque game background");
    return 1;
}
