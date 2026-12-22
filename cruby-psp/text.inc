#include <ft2build.h>
#include FT_FREETYPE_H

static FT_Library font_library;
static FT_Face font_face, chinese_face, korean_face;

static FT_Face prepare_font(VALUE size, VALUE codepoints)
{
    int pixels = NUM2INT(size);
    if (pixels < 1 || pixels > 96)
        rb_raise(rb_eArgError, "invalid font size");
    if (!font_library && FT_Init_FreeType(&font_library))
        rb_raise(rb_eRuntimeError, "unable to initialize FreeType");
    FT_Face *face = &font_face;
    const char *path = GAME_DIR "Fonts/pkmnem.ttf";
    Check_Type(codepoints, T_ARRAY);
    for (long i = 0; i < RARRAY_LEN(codepoints); ++i) {
        unsigned c = NUM2UINT(rb_ary_entry(codepoints, i));
        if (c >= 0xac00 && c <= 0xd7a3) {
            face = &korean_face;
            path = GAME_DIR "Fonts/Galmuri9.ttf";
            break;
        }
        if (c >= 0x3400 && c <= 0x9fff) {
            face = &chinese_face;
            path = GAME_DIR "Fonts/zpix.ttf";
            break;
        }
    }
    if (!*face && FT_New_Face(font_library, path, 0, face))
        rb_raise(rb_eRuntimeError, "unable to open the game font");
    if (FT_Set_Pixel_Sizes(*face, 0, pixels))
        rb_raise(rb_eRuntimeError, "unable to set font size");
    return *face;
}

static int measure_advance(FT_Face face, VALUE codepoints)
{
    Check_Type(codepoints, T_ARRAY);
    int advance = 0;
    for (long i = 0; i < RARRAY_LEN(codepoints); ++i)
        if (!FT_Load_Char(face, NUM2UINT(rb_ary_entry(codepoints, i)), FT_LOAD_DEFAULT))
            advance += face->glyph->advance.x >> 6;
    return advance;
}

/* Some game fonts have a positive hhea descender and a nominal line
 * height smaller than their glyphs. Fit the scaled font bounds as well. */
static int line_metrics(FT_Face face, int *ascent)
{
    int top = (FT_MulFix(face->bbox.yMax, face->size->metrics.y_scale) + 63) >> 6;
    int bottom = (FT_MulFix(-face->bbox.yMin, face->size->metrics.y_scale) + 63) >> 6;
    int nominal = (face->size->metrics.height + 63) >> 6;
    if (top < 0) top = 0;
    if (bottom < 0) bottom = 0;
    int height = top + bottom;
    if (height < nominal) {
        top += (nominal - height) / 2;
        height = nominal;
    }
    *ascent = top;
    return height;
}

static VALUE measure_text(VALUE self, VALUE size, VALUE codepoints)
{
    (void)self;
    FT_Face face = prepare_font(size, codepoints);
    int advance = measure_advance(face, codepoints);
    int ascent;
    int height = line_metrics(face, &ascent);
    return rb_ary_new_from_args(2, INT2NUM(advance), INT2NUM(height));
}

static VALUE draw_text(VALUE self, VALUE buffer, VALUE width, VALUE height, VALUE area,
                       VALUE size, VALUE codepoints, VALUE color, VALUE align)
{
    (void)self;
    Check_Type(buffer, T_STRING);
    int w = NUM2INT(width), h = NUM2INT(height);
    int rect[4], rgba[4];
    read_rectangle(area, rect);
    read_rectangle(color, rgba);
    int alignment = NUM2INT(align);
    if (w < 1 || h < 1 || w > 2048 || h > 2048 || RSTRING_LEN(buffer) != w * h * 4)
        rb_raise(rb_eArgError, "invalid text bitmap");

    FT_Face face = prepare_font(size, codepoints);
    int advance = measure_advance(face, codepoints);
    int x = rect[0];
    if (alignment == 1) x += (rect[2] - advance) / 2;
    if (alignment == 2) x += rect[2] - advance;
    int ascent;
    int line_height = line_metrics(face, &ascent);
    int y = rect[1] + (rect[3] - line_height) / 2 + ascent;
    rb_str_modify(buffer);
    unsigned char *pixels = (unsigned char *)RSTRING_PTR(buffer);

    for (long i = 0; i < RARRAY_LEN(codepoints); ++i) {
        if (FT_Load_Char(face, NUM2UINT(rb_ary_entry(codepoints, i)), FT_LOAD_RENDER))
            continue;
        FT_GlyphSlot glyph = face->glyph;
        FT_Bitmap *bitmap = &glyph->bitmap;
        int left = x + glyph->bitmap_left, top = y - glyph->bitmap_top;
        if (bitmap->pixel_mode == FT_PIXEL_MODE_GRAY && bitmap->pitch > 0) {
            for (unsigned row = 0; row < bitmap->rows; ++row) {
                int dy = top + (int)row;
                if (dy < 0 || dy >= h) continue;
                for (unsigned column = 0; column < bitmap->width; ++column) {
                    int dx = left + (int)column;
                    if (dx < 0 || dx >= w) continue;
                    unsigned alpha = bitmap->buffer[row * bitmap->pitch + column] * rgba[3] / 255;
                    if (!alpha) continue;
                    unsigned char *destination = pixels + 4 * (dy * w + dx);
                    unsigned base = destination[3] * (255 - alpha) / 255;
                    unsigned total = alpha + base;
                    for (int c = 0; c < 3; ++c)
                        destination[c] = (rgba[c] * alpha + destination[c] * base) / total;
                    destination[3] = total;
                }
            }
        }
        x += glyph->advance.x >> 6;
    }
    return Qnil;
}
