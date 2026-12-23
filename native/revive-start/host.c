// Draws single pictures of the animation on the Mac: host <width> <height> <second> <step 0-2, -1: only icon and name> <file.ppm>. Also makes the boot loader's picture.
#include <stdio.h>
#include <stdlib.h>
#define HOST
#include "splash.c"
int main(int n, char **a) {
    int w = atoi(a[1]), h = atoi(a[2]), k = h >= 1400 ? 2 : 1, step = atoi(a[4]); float t = atof(a[3]); FILE *f = fopen(a[5], "wb");
    u32 *all = malloc((u64)w * h * 4); prepare(k); if (step < 0) shown = step = 0; draw(k, t, w, h, step, step, 1);
    for (int y = 0; y < h; y++) { backline(t, y, w, h); for (int x = 0; x < w; x++) all[y * w + x] = line[x]; }
    int ox = (w - W * k) / 2, oy = (h - H * k) / 2; for (int y = 0; y < H * k; y++) for (int x = 0; x < W * k; x++) if (oy + y >= 0 && oy + y < h) all[(oy + y) * w + ox + x] = frame[y * W * k + x];
    fprintf(f, "P6 %d %d 255\n", w, h); for (int i = 0; i < w * h; i++) { fputc(all[i] >> 16 & 255, f); fputc(all[i] >> 8 & 255, f); fputc(all[i] & 255, f); } fclose(f);
}
