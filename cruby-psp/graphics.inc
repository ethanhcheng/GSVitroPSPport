#include <png.h>
#include <math.h>
#include <pspdisplay.h>
#include <pspge.h>
#include <stdint.h>

static VALUE allocate_pixels(VALUE size)
{
    return rb_str_new(NULL, NUM2LONG(size));
}

static VALUE read_png(VALUE self, VALUE path)
{
    (void)self;
    FILE *file = fopen(StringValueCStr(path), "rb");
    if (!file)
        rb_sys_fail("opening bitmap");

    png_image image = {0};
    image.version = PNG_IMAGE_VERSION;
    if (!png_image_begin_read_from_stdio(&image, file) ||
        image.width == 0 || image.height == 0 || image.width > 1024 || image.height > 1024) {
        png_image_free(&image);
        fclose(file);
        rb_raise(rb_eArgError, "invalid PNG or bitmap dimensions greater than 1024");
    }
    bool indexed = (image.format & PNG_FORMAT_FLAG_COLORMAP) != 0 ||
                   (size_t)image.width * image.height >= 128 * 1024;
    image.format = indexed ? PNG_FORMAT_RGBA_COLORMAP : PNG_FORMAT_RGBA;
    unsigned char palette_bytes[256 * 4] = {0};
    size_t length = PNG_IMAGE_SIZE(image);
    if (length >= 192 * 1024 && mallinfo().uordblks >= 40 * 1024 * 1024) {
        char note[192];
        snprintf(note, sizeof(note), "Bitmap %.95s: %lu KiB decoded; heap %lu KiB",
                 StringValueCStr(path), (unsigned long)(length / 1024),
                 (unsigned long)(mallinfo().uordblks / 1024));
        checkpoint(note);
    }
    if (length >= 256 * 1024 && mallinfo().uordblks >= 44 * 1024 * 1024)
        rb_gc_start();
    int state = 0;
    VALUE pixels = rb_protect(allocate_pixels, LONG2NUM(length), &state);
    if (state) {
        png_image_free(&image);
        fclose(file);
        rb_jump_tag(state);
    }
    int decoded = png_image_finish_read(&image, NULL, RSTRING_PTR(pixels), 0,
                                        indexed ? palette_bytes : NULL);
    unsigned width = image.width;
    unsigned height = image.height;
    png_image_free(&image);
    fclose(file);
    if (!decoded)
        rb_raise(rb_eArgError, "PNG decoding failed");
    VALUE palette = indexed ? rb_str_new((const char *)palette_bytes, sizeof(palette_bytes)) : Qnil;
    return rb_ary_new_from_args(4, UINT2NUM(width), UINT2NUM(height), pixels, palette);
}

static void read_rectangle(VALUE rectangle, int coordinates[4]);

static double canvas_scale = 1.0, canvas_x = 0.0, canvas_y = 0.0;

enum { FRAME_STRIDE = 512, FRAME_HEIGHT = 272 };
static uint32_t *back_buffer;
static uintptr_t video_memory;

static uint32_t *drawing_buffer(int *stride)
{
    if (back_buffer) {
        *stride = FRAME_STRIDE;
        return (uint32_t *)((uintptr_t)back_buffer | 0x40000000);
    }
    void *current = NULL;
    int format = 0;
    if (sceDisplayGetFrameBuf(&current, stride, &format, PSP_DISPLAY_SETBUF_IMMEDIATE) < 0 ||
        !current || format != PSP_DISPLAY_PIXEL_FORMAT_8888)
        return NULL;
    return (uint32_t *)((uintptr_t)current | 0x40000000);
}


static VALUE set_canvas(VALUE self, VALUE width, VALUE height)
{
    (void)self;
    double w = NUM2DBL(width), h = NUM2DBL(height);
    if (w <= 0 || h <= 0)
        rb_raise(rb_eArgError, "invalid graphics dimensions");
    double xscale = 480 / w, yscale = 272 / h;
    canvas_scale = xscale < yscale ? xscale : yscale;
    canvas_x = (480 - w * canvas_scale) / 2;
    canvas_y = (272 - h * canvas_scale) / 2;
    return Qnil;
}

#include "ge-background.inc"

static VALUE blit_bitmap(VALUE self, VALUE pixels, VALUE width, VALUE height, VALUE x, VALUE y,
                         VALUE opacity, VALUE clip, VALUE area, VALUE transform, VALUE palette, VALUE effects)
{
    (void)self;
    Check_Type(pixels, T_STRING);
    int w = NUM2INT(width), h = NUM2INT(height);
    int x0 = NUM2INT(x), y0 = NUM2INT(y);
    unsigned alpha = NUM2UINT(opacity);
    const unsigned char *colors = NIL_P(palette) ? NULL : (const unsigned char *)StringValuePtr(palette);
    if (colors && RSTRING_LEN(palette) != 1024)
        rb_raise(rb_eArgError, "invalid PNG palette");
    if (w < 1 || h < 1 || w > 2048 || h > 2048 || alpha > 255 ||
        RSTRING_LEN(pixels) != w * h * (colors ? 1 : 4))
        rb_raise(rb_eArgError, "invalid RGBA bitmap");

    int source[4];
    read_rectangle(area, source);
    int zoomed_w = NUM2INT(rb_ary_entry(transform, 0));
    int zoomed_h = NUM2INT(rb_ary_entry(transform, 1));
    bool mirror = RTEST(rb_ary_entry(transform, 2));
    int blend = 0, tone[4] = {0}, tint[4] = {0};
    if (!NIL_P(effects)) {
        blend = NUM2INT(rb_ary_entry(effects, 0));
        read_rectangle(rb_ary_entry(effects, 1), tone);
        read_rectangle(rb_ary_entry(effects, 2), tint);
    }
    if (source[2] <= 0 || source[3] <= 0 || zoomed_w <= 0 || zoomed_h <= 0)
        return INT2FIX(0);

    int left = (int)floor(canvas_x + x0 * canvas_scale);
    int top = (int)floor(canvas_y + y0 * canvas_scale);
    int right = (int)ceil(canvas_x + ((double)x0 + zoomed_w) * canvas_scale);
    int bottom = (int)ceil(canvas_y + ((double)y0 + zoomed_h) * canvas_scale);
    if (right <= left || bottom <= top)
        return INT2FIX(0);
    int clip_left = (int)ceil(canvas_x), clip_top = (int)ceil(canvas_y);
    int clip_right = 480 - clip_left, clip_bottom = 272 - clip_top;
    if (!NIL_P(clip)) {
        int r[4];
        read_rectangle(clip, r);
        int cx = (int)floor(canvas_x + r[0] * canvas_scale);
        int cy = (int)floor(canvas_y + r[1] * canvas_scale);
        int cr = (int)ceil(canvas_x + ((double)r[0] + r[2]) * canvas_scale);
        int cb = (int)ceil(canvas_y + ((double)r[1] + r[3]) * canvas_scale);
        if (cx > clip_left) clip_left = cx;
        if (cy > clip_top) clip_top = cy;
        if (cr < clip_right) clip_right = cr;
        if (cb < clip_bottom) clip_bottom = cb;
    }

    int stride;
    uint32_t *screen = drawing_buffer(&stride);
    if (!screen)
        rb_raise(rb_eRuntimeError, "PSP framebuffer unavailable");
    const unsigned char *rgba = (const unsigned char *)RSTRING_PTR(pixels);
    unsigned drawn = 0;
    int start_x = left > clip_left ? left : clip_left;
    int end_x = right < clip_right ? right : clip_right;
    if (alpha == 255 && colors && NIL_P(effects) && !mirror &&
        source[0] == 0 && source[1] == 0 && source[2] == w && source[3] == h &&
        start_x < end_x && top >= clip_top && bottom <= clip_bottom &&
        draw_ge_background(pixels, palette, w, h, left, top, right, bottom, start_x, end_x))
        return UINT2NUM((end_x - start_x) * (bottom - top));
    if (start_x >= end_x || top >= clip_bottom || bottom <= clip_top || !alpha)
        return INT2FIX(0);
    int source_columns[480];
    for (int dx = start_x; dx < end_x; ++dx) {
        int64_t sx = ((int64_t)dx - left) * source[2] / ((int64_t)right - left);
        sx = source[0] + (mirror ? source[2] - sx - 1 : sx);
        source_columns[dx] = sx < 0 || sx >= w ? -1 : (int)sx;
    }
    for (int dy = top > clip_top ? top : clip_top; dy < bottom && dy < clip_bottom; ++dy) {
        int64_t sy = source[1] + ((int64_t)dy - top) * source[3] / ((int64_t)bottom - top);
        if (sy < 0 || sy >= h) continue;
        if (!colors && alpha == 255 && NIL_P(effects)) {
            const unsigned char *row = rgba + (size_t)sy * w * 4;
            uint32_t *out = screen + dy * stride;
            for (int dx = start_x; dx < end_x; ++dx) {
                int sx = source_columns[dx];
                if (sx < 0) continue;
                uint32_t color;
                memcpy(&color, row + sx * 4, sizeof(color));
                unsigned a = color >> 24;
                if (a == 0) continue;
                if (a == 255) {
                    out[dx] = color;
                } else {
                    uint32_t base = out[dx], result = 0xff000000;
                    for (unsigned shift = 0; shift < 24; shift += 8) {
                        unsigned value = ((color >> shift) & 255) * a +
                                         ((base >> shift) & 255) * (255 - a);
                        result |= (value / 255) << shift;
                    }
                    out[dx] = result;
                }
                ++drawn;
            }
            continue;
        }
        for (int dx = start_x; dx < end_x; ++dx) {
            int sx = source_columns[dx];
            if (sx < 0) continue;
            size_t pixel = (size_t)(sy * w + sx);
            const unsigned char *p = colors ? colors + 4 * rgba[pixel] : rgba + 4 * pixel;
            unsigned a = p[3] * alpha / 255;
            if (!a) continue;
            volatile uint32_t *destination = screen + dy * stride + dx;
            if (!NIL_P(effects)) {
                uint32_t previous = *destination;
                uint32_t result = 0xff000000;
                int gray = (p[0] * 30 + p[1] * 59 + p[2] * 11) / 100;
                for (unsigned component = 0; component < 3; ++component) {
                    int channel = (p[component] * (255 - tone[3]) + gray * tone[3]) / 255 + tone[component];
                    channel = channel < 0 ? 0 : channel > 255 ? 255 : channel;
                    channel = (channel * (255 - tint[3]) + tint[component] * tint[3]) / 255;
                    unsigned shift = 8 * component;
                    int base = (previous >> shift) & 255;
                    int value = (int)a * channel / 255;
                    if (blend == 1) value = base + value;
                    else if (blend == 2) value = base - value;
                    else value = (base * (255 - (int)a) + channel * (int)a) / 255;
                    value = value < 0 ? 0 : value > 255 ? 255 : value;
                    result |= (uint32_t)value << shift;
                }
                *destination = result;
            } else if (a == 255) {
                *destination = 0xff000000 | p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16);
            } else {
                uint32_t previous = *destination;
                uint32_t result = 0xff000000;
                for (unsigned channel = 0; channel < 3; ++channel) {
                    unsigned shift = 8 * channel;
                    unsigned base = (previous >> shift) & 255;
                    result |= ((p[channel] * a + base * (255 - a)) / 255) << shift;
                }
                *destination = result;
            }
            ++drawn;
        }
    }
    return UINT2NUM(drawn);
}

static void read_rectangle(VALUE rectangle, int coordinates[4])
{
    Check_Type(rectangle, T_ARRAY);
    if (RARRAY_LEN(rectangle) != 4)
        rb_raise(rb_eArgError, "expected a four-component rectangle");
    for (int i = 0; i < 4; ++i)
        coordinates[i] = NUM2INT(rb_ary_entry(rectangle, i));
}

static VALUE copy_pixels(VALUE self, VALUE dest, VALUE dest_width, VALUE dest_height, VALUE dest_rect,
                         VALUE source, VALUE source_width, VALUE source_height, VALUE source_rect,
                         VALUE opacity, VALUE palette)
{
    (void)self;
    Check_Type(dest, T_STRING);
    Check_Type(source, T_STRING);
    int dw = NUM2INT(dest_width), dh = NUM2INT(dest_height);
    int sw = NUM2INT(source_width), sh = NUM2INT(source_height);
    unsigned overall_alpha = NUM2UINT(opacity);
    const unsigned char *colors = NIL_P(palette) ? NULL : (const unsigned char *)StringValuePtr(palette);
    if (colors && RSTRING_LEN(palette) != 1024)
        rb_raise(rb_eArgError, "invalid PNG palette");
    int dst[4], src[4];
    read_rectangle(dest_rect, dst);
    read_rectangle(source_rect, src);
    if (dw < 1 || dh < 1 || sw < 1 || sh < 1 || dw > 2048 || dh > 2048 ||
        sw > 2048 || sh > 2048 || RSTRING_LEN(dest) != dw * dh * 4 ||
        RSTRING_LEN(source) != sw * sh * (colors ? 1 : 4) || overall_alpha > 255)
        rb_raise(rb_eArgError, "invalid bitmap buffers");
    if (dst[2] <= 0 || dst[3] <= 0 || src[2] <= 0 || src[3] <= 0)
        return Qnil;

    rb_str_modify(dest);
    unsigned char *pixels = (unsigned char *)RSTRING_PTR(dest);
    const unsigned char *original = (const unsigned char *)RSTRING_PTR(source);
    int64_t right = (int64_t)dst[0] + dst[2], bottom = (int64_t)dst[1] + dst[3];
    if (right > dw) right = dw;
    if (bottom > dh) bottom = dh;

    bool unscaled = src[2] == dst[2] && src[3] == dst[3];
    for (int64_t y = dst[1] < 0 ? 0 : dst[1]; y < bottom; ++y) {
        int64_t sy = src[1] + (unscaled ? y - dst[1] : (y - dst[1]) * src[3] / dst[3]);
        if (sy < 0 || sy >= sh) continue;
        for (int64_t x = dst[0] < 0 ? 0 : dst[0]; x < right; ++x) {
            int64_t sx = src[0] + (unscaled ? x - dst[0] : (x - dst[0]) * src[2] / dst[2]);
            if (sx < 0 || sx >= sw) continue;
            size_t pixel = (size_t)(sy * sw + sx);
            const unsigned char *from = colors ? colors + 4 * original[pixel] : original + 4 * pixel;
            unsigned char *to = pixels + 4 * (y * dw + x);
            unsigned alpha = from[3] * overall_alpha / 255;
            if (!alpha) continue;
            if (alpha == 255) {
                memcpy(to, from, 4);
                continue;
            }
            unsigned base = to[3] * (255 - alpha) / 255;
            unsigned combined = alpha + base;
            for (int component = 0; component < 3; ++component)
                to[component] = (from[component] * alpha + to[component] * base) / combined;
            to[3] = combined;
        }
    }
    return Qnil;
}

static VALUE expand_palette(VALUE self, VALUE indexes, VALUE palette)
{
    (void)self;
    Check_Type(indexes, T_STRING);
    Check_Type(palette, T_STRING);
    long entries = RSTRING_LEN(palette) / 4, count = RSTRING_LEN(indexes);
    if (entries < 1 || entries > 256 || count > 2048 * 2048)
        rb_raise(rb_eArgError, "invalid indexed bitmap");
    VALUE result = rb_str_new(NULL, 4 * count);
    const unsigned char *colors = (const unsigned char *)RSTRING_PTR(palette);
    const unsigned char *source = (const unsigned char *)RSTRING_PTR(indexes);
    unsigned char *target = (unsigned char *)RSTRING_PTR(result);
    for (long i = 0; i < count; ++i) {
        if (source[i] >= entries)
            rb_raise(rb_eArgError, "invalid PNG palette index");
        memcpy(target + i * 4, colors + source[i] * 4, 4);
    }
    return result;
}

static VALUE draw_overlay(VALUE self, VALUE rect, VALUE color)
{
    (void)self;
    int r[4], rgba[4];
    read_rectangle(rect, r);
    read_rectangle(color, rgba);
    int left = (int)floor(canvas_x + r[0] * canvas_scale);
    int top = (int)floor(canvas_y + r[1] * canvas_scale);
    int right = (int)ceil(canvas_x + ((double)r[0] + r[2]) * canvas_scale);
    int bottom = (int)ceil(canvas_y + ((double)r[1] + r[3]) * canvas_scale);
    if (left < 0) left = 0;
    if (top < 0) top = 0;
    if (right > 480) right = 480;
    if (bottom > 272) bottom = 272;
    int stride;
    uint32_t *screen = drawing_buffer(&stride);
    if (!screen)
        return Qnil;
    for (int y = top; y < bottom; ++y) {
        for (int x = left; x < right; ++x) {
            uint32_t previous = screen[y * stride + x], result = 0xff000000;
            for (unsigned c = 0; c < 3; ++c) {
                unsigned shift = 8 * c, base = previous >> shift & 255;
                unsigned value = (base * (255 - rgba[3]) + rgba[c] * rgba[3]) / 255;
                result |= value << shift;
            }
            screen[y * stride + x] = result;
        }
    }
    return Qnil;
}

static VALUE rotate_hue(VALUE self, VALUE pixels, VALUE rotation)
{
    (void)self;
    int angle = NUM2INT(rotation) % 360;
    if (!angle)
        return Qnil;
    Check_Type(pixels, T_STRING);
    rb_str_modify(pixels);
    unsigned char *rgba = (unsigned char *)RSTRING_PTR(pixels);
    for (long i = 0; i + 3 < RSTRING_LEN(pixels); i += 4) {
        int r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
        int high = r > g ? r : g;
        int low = r < g ? r : g;
        if (b > high) high = b;
        if (b < low) low = b;
        int chroma = high - low;
        if (!chroma || !rgba[i + 3])
            continue;

        int hue;
        if (high == r)
            hue = 60 * (g - b) / chroma;
        else if (high == g)
            hue = 120 + 60 * (b - r) / chroma;
        else
            hue = 240 + 60 * (r - g) / chroma;

        hue = (hue + angle + 720) % 360;
        int sector = hue / 60;
        int fraction = hue % 60;
        unsigned char middle = low + chroma * ((sector & 1) ? 60 - fraction : fraction) / 60;
        unsigned char channels[6][3] = {
            {high, middle, low}, {middle, high, low}, {low, high, middle},
            {low, middle, high}, {middle, low, high}, {high, low, middle}
        };
        memcpy(rgba + i, channels[sector], 3);
    }
    return Qnil;
}

static VALUE capture_frame(VALUE self, VALUE width, VALUE height)
{
    (void)self;
    int w = NUM2INT(width), h = NUM2INT(height);
    if (w <= 0 || w > 1024 || h <= 0 || h > 1024)
        rb_raise(rb_eArgError, "invalid capture dimensions");

    void *buffer = NULL;
    int stride = 0, format = 0;
    if (sceDisplayGetFrameBuf(&buffer, &stride, &format, PSP_DISPLAY_SETBUF_IMMEDIATE) < 0 ||
        !buffer || format != PSP_DISPLAY_PIXEL_FORMAT_8888)
        rb_raise(rb_eRuntimeError, "PSP display buffer unavailable");

    const uint32_t *display = (const uint32_t *)((uintptr_t)buffer | 0x40000000);
    VALUE pixels = rb_str_new(NULL, w * h * (long)sizeof(uint32_t));
    uint32_t *image = (uint32_t *)RSTRING_PTR(pixels);
    int columns[1024];
    for (int x = 0; x < w; ++x) {
        int dx = (int)(canvas_x + (x + 0.5) * canvas_scale);
        columns[x] = dx < 0 ? 0 : dx > 479 ? 479 : dx;
    }
    for (int y = 0; y < h; ++y) {
        int dy = (int)(canvas_y + (y + 0.5) * canvas_scale);
        dy = dy < 0 ? 0 : dy > 271 ? 271 : dy;
        for (int x = 0; x < w; ++x)
            image[y * w + x] = display[dy * stride + columns[x]] | 0xff000000;
    }
    return pixels;
}

static VALUE clear_pixels(VALUE self, VALUE pixels)
{
    (void)self;
    Check_Type(pixels, T_STRING);
    rb_str_modify(pixels);
    memset(RSTRING_PTR(pixels), 0, RSTRING_LEN(pixels));
    return Qnil;
}

static VALUE wait_frame(VALUE self)
{
    (void)self;
    sceDisplayWaitVblankStart();
    return Qnil;
}

static VALUE clear_frame(VALUE self)
{
    (void)self;
    if (!back_buffer) {
        video_memory = (uintptr_t)sceGeEdramGetAddr();
        back_buffer = (uint32_t *)video_memory + FRAME_STRIDE * FRAME_HEIGHT;
        drawing_game = 1;
    }
    int stride;
    uint32_t *screen = drawing_buffer(&stride);
    memset(screen, 0, stride * FRAME_HEIGHT * sizeof(*screen));
    return Qnil;
}

static VALUE present_frame(VALUE self)
{
    (void)self;
    const size_t frame_size = FRAME_STRIDE * FRAME_HEIGHT * sizeof(*back_buffer);
    if (sceDisplaySetFrameBuf(back_buffer, FRAME_STRIDE, PSP_DISPLAY_PIXEL_FORMAT_8888,
                              PSP_DISPLAY_SETBUF_NEXTFRAME) < 0)
        rb_raise(rb_eRuntimeError, "PSP framebuffer swap failed");
    sceDisplayWaitVblankStart();
    back_buffer = (uint32_t *)((uintptr_t)back_buffer == video_memory ?
                               video_memory + frame_size : video_memory);
    return Qnil;
}

static VALUE read_buttons(VALUE self)
{
    (void)self;
    SceCtrlData state = {0};
    sceCtrlPeekBufferPositive(&state, 1);
    SceCtrlLatch latch = {0};
    sceCtrlReadLatch(&latch);
    return UINT2NUM(state.Buttons | latch.uiMake);
}

static VALUE uptime(VALUE self)
{
    (void)self;
    return DBL2NUM(sceKernelGetSystemTimeWide() / 1000000.0);
}

static VALUE heap_used(VALUE self)
{
    (void)self;
    return ULONG2NUM(mallinfo().uordblks / 1024);
}

static VALUE log_message(VALUE self, VALUE message)
{
    (void)self;
    checkpoint(StringValueCStr(message));
    return Qnil;
}

#include "psp_text.inc"

static void init_graphics(void)
{
    rb_global_variable(&ge_pixels);
    rb_global_variable(&ge_colors);
    VALUE native = rb_define_module("PSPGraphics");
    rb_define_singleton_method(native, "read_png", read_png, 1);
    rb_define_singleton_method(native, "overlay", draw_overlay, 2);
    rb_define_singleton_method(native, "canvas", set_canvas, 2);
    rb_define_singleton_method(native, "blit", blit_bitmap, 11);
    rb_define_singleton_method(native, "copy_pixels", copy_pixels, 10);
    rb_define_singleton_method(native, "expand_palette", expand_palette, 2);
    rb_define_singleton_method(native, "clear_pixels", clear_pixels, 1);
    rb_define_singleton_method(native, "capture_frame", capture_frame, 2);
    rb_define_singleton_method(native, "rotate_hue", rotate_hue, 2);
    rb_define_singleton_method(native, "wait_frame", wait_frame, 0);
    rb_define_singleton_method(native, "clear_frame", clear_frame, 0);
    rb_define_singleton_method(native, "present_frame", present_frame, 0);
    rb_define_singleton_method(native, "buttons", read_buttons, 0);
    rb_define_singleton_method(native, "uptime", uptime, 0);
    rb_define_singleton_method(native, "log", log_message, 1);
    rb_define_singleton_method(native, "heap_used", heap_used, 0);
    rb_define_singleton_method(native, "measure_text", measure_text, 2);
    rb_define_singleton_method(native, "draw_text", draw_text, 8);
}
