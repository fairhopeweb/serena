// Included by WebKitGTK.c. WebKitGTK and SDL share their window thread and display.
typedef struct { short x, y; unsigned short width, height; } SerenaXRect;
static struct {
  void (*shape_rects)(P, XID, int, int, int, const SerenaXRect *, int, int, int);
  SerenaXRect *(*shape_get)(P, XID, int, int *, int *);
  int (*XFree)(void *);
  void (*shape_mask)(P, XID, int, int, int, XID, int);
  P (*gtk_widget_get_screen)(P);
  P (*gdk_screen_get_rgba_visual)(P);
  void (*gtk_widget_set_visual)(P, P);
  void (*gtk_widget_set_app_paintable)(P, int);
  void (*gtk_widget_queue_draw)(P);
  void (*gdk_window_input_shape_combine_region)(P, P, int, int);
  void (*gdk_window_set_opaque_region)(P, P);
  P (*cairo_region_create_rectangle)(const SerenaWebBand *);
  int (*cairo_region_subtract_rectangle)(P, const SerenaWebBand *);
  int (*cairo_region_contains_point)(P, int, int);
  void (*cairo_region_destroy)(P);
  void (*cairo_save)(P);
  void (*cairo_restore)(P);
  void (*cairo_set_operator)(P, int);
  void (*cairo_rectangle)(P, double, double, double, double);
  void (*cairo_fill)(P);
} foreground;

static bool bind_foreground(P library, int backend) {
  if (backend == SERENA_WEB_X11) {
    static P extension;
    if (!extension) extension = dlopen("libXext.so.6", RTLD_NOW | RTLD_LOCAL);
    if (!extension) return false;
    foreground.shape_rects = dlsym(extension, "XShapeCombineRectangles");
    foreground.shape_mask = dlsym(extension, "XShapeCombineMask");
    foreground.shape_get = dlsym(extension, "XShapeGetRectangles");
    foreground.XFree = dlsym(extension, "XFree");
    return foreground.shape_rects && foreground.shape_mask &&
           foreground.shape_get && foreground.XFree;
  }
#define BIND(name) if (!(foreground.name = dlsym(library, #name))) return false
  BIND(gtk_widget_get_screen);
  BIND(gdk_screen_get_rgba_visual);
  BIND(gtk_widget_set_visual);
  BIND(gtk_widget_set_app_paintable);
  BIND(gtk_widget_queue_draw);
  BIND(gdk_window_input_shape_combine_region);
  BIND(gdk_window_set_opaque_region);
  BIND(cairo_region_create_rectangle);
  BIND(cairo_region_subtract_rectangle);
  BIND(cairo_region_contains_point);
  BIND(cairo_region_destroy);
  BIND(cairo_save);
  BIND(cairo_restore);
  BIND(cairo_set_operator);
  BIND(cairo_rectangle);
  BIND(cairo_fill);
#undef BIND
  return true;
}

static int clear_foreground(P widget, P cr, SerenaNativeWeb *web) {
  (void)widget;
  if (!web->band_count) return 0;
  foreground.cairo_save(cr);
  foreground.cairo_set_operator(cr, 0); // CAIRO_OPERATOR_CLEAR
  for (size_t i = 0; i < web->band_count; ++i) {
    SerenaWebBand b = web->bands[i];
    foreground.cairo_rectangle(cr, b.x, b.y, b.width, b.height);
  }
  foreground.cairo_fill(cr);
  foreground.cairo_restore(cr);
  return 0;
}

static void prepare_foreground(SerenaNativeWeb *web) {
  if (api.backend != SERENA_WEB_WAYLAND) return;
  P screen = foreground.gtk_widget_get_screen(web->window);
  P visual = foreground.gdk_screen_get_rgba_visual(screen);
  if (visual) foreground.gtk_widget_set_visual(web->window, visual);
  foreground.gtk_widget_set_app_paintable(web->window, 1);
  // Clear after the GTK container has drawn the document on every frame.
  api.g_signal_connect_data(web->window, "draw", (Signal)clear_foreground, web, NULL, 1);
}

void serena_web_compose(SerenaNativeWeb *web, int width, int height,
                        const SerenaWebBand *bands, size_t count) {
  if (atomic_load(&web->closed) || !pthread_equal(api.owner, pthread_self())) return;
  if (api.backend == SERENA_WEB_X11) {
    // ShapeBounding also constrains input. Restore the natural window extent before subtracting.
    foreground.shape_mask(api.display, web->xid, 0, 0, 0, 0, 0);
    for (size_t i = 0; i < count; ++i) {
      SerenaWebBand b = bands[i];
      if (b.x < 0 || b.x > INT16_MAX || b.y < 0 || b.y > INT16_MAX ||
          b.width > UINT16_MAX || b.height > UINT16_MAX) continue;
      SerenaXRect rect = {(short)b.x, (short)b.y, (unsigned short)b.width,
                          (unsigned short)b.height};
      foreground.shape_rects(api.display, web->xid, 0, 0, 0, &rect, 1, 3, 0); // ShapeSubtract
    }
    api.XFlush(api.display);
    return;
  }
  P native = api.gtk_widget_get_window(web->window);
  if (!native || count > SIZE_MAX / sizeof(*bands)) return;
  SerenaWebBand *copy = NULL;
  if (count) {
    copy = malloc(count * sizeof(*bands));
    if (!copy) return;
    memcpy(copy, bands, count * sizeof(*bands));
  }
  free(web->bands);
  web->bands = copy;
  web->band_count = count;
  SerenaWebBand bounds = {0, 0, width, height};
  P region = foreground.cairo_region_create_rectangle(&bounds);
  for (size_t i = 0; i < count; ++i)
    foreground.cairo_region_subtract_rectangle(region, &bands[i]);
  foreground.gdk_window_input_shape_combine_region(native, region, 0, 0);
  foreground.gdk_window_set_opaque_region(native, NULL);
  if (web->input_region) foreground.cairo_region_destroy(web->input_region);
  web->input_region = region;
  foreground.gtk_widget_queue_draw(web->window);
}

bool serena_web_contains(SerenaNativeWeb *web, int x, int y) {
  if (atomic_load(&web->closed) || !pthread_equal(api.owner, pthread_self())) return false;
  // Wayland has no input-region readback. Query the actual region submitted to GDK.
  if (api.backend == SERENA_WEB_WAYLAND)
    return !web->input_region ||
           foreground.cairo_region_contains_point(web->input_region, x, y);
  int count = 0, order = 0;
  SerenaXRect *rects = foreground.shape_get(api.display, web->xid, 0, &count, &order);
  bool hit = false;
  for (int i = 0; i < count; ++i) {
    SerenaXRect r = rects[i];
    if (x >= r.x && x < r.x + r.width && y >= r.y && y < r.y + r.height) {
      hit = true;
      break;
    }
  }
  if (rects) foreground.XFree(rects);
  return hit;
}
