// Compare the native HarfBuzz output order, not Serena's paragraph layout.
#include <hb.h>
#include <hb-ot.h>
#include <stdio.h>
#include <string.h>

static int shape(const char *path, const char *text, hb_direction_t direction) {
  hb_blob_t *blob = hb_blob_create_from_file_or_fail(path);
  if (!blob) return 1;
  hb_face_t *face = hb_face_create(blob, 0);
  hb_font_t *font = hb_font_create(face);
  hb_ot_font_set_funcs(font);
  hb_buffer_t *buffer = hb_buffer_create();
  hb_buffer_add_utf8(buffer, text, -1, 0, -1);
  hb_buffer_set_direction(buffer, direction);
  hb_buffer_set_language(buffer, hb_language_from_string("und", -1));
  hb_buffer_guess_segment_properties(buffer);
  hb_shape(font, buffer, NULL, 0);

  unsigned count = 0, n = 0;
  const hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buffer, &count);
  const hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(buffer, &n);
  int failed = !info || !pos || !count || count != n || !hb_buffer_allocation_successful(buffer);
  printf("%s %u\n", path, hb_face_get_upem(face));
  for (unsigned i = 0; i < count && !failed; ++i) {
    printf(" %u:%u:%d:%d:%d:%d\n", info[i].codepoint, info[i].cluster, pos[i].x_advance,
           pos[i].y_advance, pos[i].x_offset, pos[i].y_offset);
    if (!info[i].codepoint) failed = 1;
  }
  hb_buffer_destroy(buffer);
  hb_font_destroy(font);
  hb_face_destroy(face);
  hb_blob_destroy(blob);
  return failed;
}

int main(void) {
  printf("HarfBuzz %s\n", hb_version_string());
  return strcmp(hb_version_string(), HB_VERSION_STRING) != 0 ||
         shape("Inter-Regular.ttf", "AVATAR 123", HB_DIRECTION_LTR) ||
         shape("Inter-Regular.ttf", "a\xCC\x81", HB_DIRECTION_LTR) ||
         shape("NotoSansArabic-Regular.ttf", "سلام", HB_DIRECTION_RTL) ||
         shape("NotoSansArabic-Regular.ttf", "بِ", HB_DIRECTION_RTL) ||
         shape("NotoSansHebrew-Regular.ttf", "אב", HB_DIRECTION_RTL) ||
         shape("NotoSansDevanagari-Regular.ttf", "कि", HB_DIRECTION_LTR) ||
         shape("NotoSansDevanagari-Regular.ttf", "क्षि", HB_DIRECTION_LTR);
}
