// OSStudio Revive start animation. Runs as the very first program (rdinit): draws on the framebuffer in the background and
// hands over to SystemRescue's own /init. Static, no libc. Build: scripts in this folder (build.sh).
typedef unsigned char u8; typedef unsigned int u32; typedef unsigned long u64; typedef long i64;
#ifndef HOST
static inline i64 sc(i64 n, i64 a, i64 b, i64 c, i64 d) {
    i64 r; register i64 r10 __asm__("r10") = d;
    __asm__ volatile("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c), "r"(r10) : "rcx", "r11", "memory"); return r;
}
enum { READ = 0, WRITE = 1, OPEN = 2, CLOSE = 3, IOCTL = 16, PWRITE = 18, ACCESS = 21, NANOSLEEP = 35, GETPID = 39, SOCKET = 41, CONNECT = 42, FORK = 57, EXECVE = 59, EXIT = 60, MKDIR = 83, SETSID = 112, MOUNT = 165, CLOCK = 228 };
void *memset(void *p, int v, u64 n) { u8 *d = p; while (n--) *d++ = v; return p; }
void *memcpy(void *p, const void *q, u64 n) { u8 *d = p; const u8 *s = q; while (n--) *d++ = *s++; return p; }
#endif
#ifdef HOST
#define ART(n, f) __asm__(".section __TEXT,__const\n.globl _" #n "\n_" #n ":\n.incbin \"" f "\"\n.text"); extern const u8 n[];
#else
#define ART(n, f) __asm__(".section .rodata\n.global " #n "\n" #n ":\n.incbin \"" f "\"\n.previous"); extern const u8 n[];
#endif
ART(logo1, "logo1.raw") ART(logo2, "logo2.raw") ART(text1, "text1.raw") ART(text2, "text2.raw") ART(steps1, "steps1.raw") ART(steps2, "steps2.raw")

struct fix { char id[16]; u64 smem; u32 len, type, aux, visual; unsigned short xs, ys, yw; u32 line; u64 mmio; u32 mlen, accel; unsigned short cap, res[2]; };
struct var { u32 xres, yres, xv, yv, xo, yo, bpp, rest[33]; };
enum { W = 440, H = 400, LOGO = 112, LX = (W - LOGO) / 2, CY = 100, LY = CY - LOGO / 2, TH = 90, TY = 214, SH = 30, SY = 322, BW = 240, BX = (W - BW) / 2, BY = 376, BH = 4 };
static float radius[W * H * 4], ringa[W * H * 4], ringt[W * H * 4], back[8192 * 3 + 64];   // distance from the logo's centre, ring: coverage and angle (0..1), one line of the background
static u32 frame[W * H * 4], line[8192];

static float root(float x) { return __builtin_sqrtf(x); }
static float clamp(float x) { return x < 0 ? 0 : x > 1 ? 1 : x; }
static float smooth(float x) { x = clamp(x); return x * x * (3 - 2 * x); }
static float mix(float a, float b, float t) { return a + (b - a) * t; }
static float wave(float t) { t -= (int)t; t = t < .5f ? t * 2 : 2 - t * 2; return smooth(t); }   // 0..1..0

static float swing(float turns) {                                              // sine, -1..1
    turns -= (int)turns; if (turns < 0) turns += 1; float x = turns < .5f ? turns * 4 - 1 : 3 - turns * 4; return x * (1.5f - .5f * x * x);
}
/// Two soft colours drifting over the whole screen, as behind the start of OS Studio. Fills `back` with one line.
static void background(float t, int y, int w, int h) {
    float s = h / 800.f, soft = 330 * s;
    float ax = .32f * w + swing(t * .0557f) * 60 * s, ay = .32f * h + swing(t * .0477f + .25f) * 40 * s, ar = .30f * w;
    float bx = .72f * w + swing(t * .0446f + .25f) * 70 * s, by = .70f * h + swing(t * .0525f) * 50 * s, br = .25f * w, last[3];
    for (int x = 0; x <= w + 15; x += 16) {
        float a = .22f * smooth((ar + soft - root((x - ax) * (x - ax) + (y - ay) * (y - ay))) / (2 * soft)), b = .16f * smooth((br + soft - root((x - bx) * (x - bx) + (y - by) * (y - by))) / (2 * soft));
        float c[3] = {mix(mix(50, 10, a), 191, b), mix(mix(50, 132, a), 90, b), mix(mix(50, 255, a), 242, b)};
        if (x) for (int i = 0; i < 16; i++) for (int n = 0; n < 3; n++) back[(x - 16 + i) * 3 + n] = last[n] + (c[n] - last[n]) * i / 16;
        for (int n = 0; n < 3; n++) last[n] = c[n];
    }
}
static u32 seed = 7;
static float grain(void) { seed = seed * 1664525 + 1013904223; return (seed >> 24) / 255.f - .5f; }   // hides banding in the colours
static u32 pixel(const float *c) { u32 v = 0; for (int i = 0; i < 3; i++) v = v << 8 | (u32)(c[i] < 0 ? 0 : c[i] > 255 ? 255 : c[i] + .5f); return v; }
static void backline(float t, int y, int w, int h) {
    background(t, y, w, h);
    for (int x = 0; x < w; x++) { float g = grain(), c[3] = {back[x * 3] + g, back[x * 3 + 1] + g, back[x * 3 + 2] + g}; line[x] = pixel(c); }
}

static void prepare(int k) {
    for (int y = 0; y < H * k; y++) for (int x = 0; x < W * k; x++) {
        float dx = (x + .5f) / k - W / 2.f, dy = (y + .5f) / k - CY, r = root(dx * dx + dy * dy), e = r > 82 ? r - 82 : 82 - r;
        radius[y * W * k + x] = r; ringa[y * W * k + x] = clamp((2.f - e) * k + .5f);
        float ax = dx < 0 ? -dx : dx, ay = dy < 0 ? -dy : dy, q = ax > ay ? ay / ax : ax / (ay + 1e-6f), a = q * (.9724f - .1919f * q * q) / 6.2832f;   // atan, in turns
        if (ay > ax) a = .25f - a;
        if (dx < 0) a = .5f - a;
        if (dy < 0) a = 1 - a;
        ringt[y * W * k + x] = a >= 1 ? 0 : a;
    }
}
static void over(float *c, const u8 *p, float share) { float a = p[3] / 255.f * share; for (int i = 0; i < 3; i++) c[i] = c[i] * (1 - a) + p[i] * share; }
static float shown = 1;                                                         // ring, steps and bar: 0 as in the boot loader's picture, 1 all there
/// The middle of the picture. `from`, `to`, `fade`: the row of steps changes from one state to the next.
static void draw(int k, float t, int w, int h, int from, int to, float fade) {
    const u8 *logo = k == 2 ? logo2 : logo1, *text = k == 2 ? text2 : text1, *steps = k == 2 ? steps2 : steps1;
    float pulse = wave(t * .35f), turn = t * 220 / 360, disc = 95 * (.94f + .06f * pulse), lift = 3 * pulse * k * shown;
    float s = t * .8f / 1.4f; s -= (int)s; float mid = s * 1.4f - .2f, half = 45.f / BW;
    int ox = (w - W * k) / 2, oy = (h - H * k) / 2;
    for (int y = 0; y < H * k; y++) {
        int row = oy + y; background(t, row < 0 ? 0 : row, w, h);
        for (int x = 0; x < W * k; x++) {
            int at = ox + x < 0 ? 0 : ox + x >= w ? w - 1 : ox + x; float g = grain(), r = radius[y * W * k + x], c[3] = {back[at * 3] + g, back[at * 3 + 1] + g, back[at * 3 + 2] + g};
            float glow = clamp((disc - r) * k + .5f) * (.10f + .08f * pulse) * shown + smooth(1 - r / 105) * .14f;
            c[0] = mix(c[0], 10, glow); c[1] = mix(c[1], 132, glow); c[2] = mix(c[2], 255, glow);
            float ring = ringa[y * W * k + x] * shown;
            if (ring > 0) {                                                     // turning arc with a colour run
                float u = ringt[y * W * k + x] - turn; u -= (int)u; if (u < 0) u += 1;
                float v = clamp(u / .32f), lit = u < .32f ? smooth(v * 2.2f) * clamp((.32f - u) * 6.28f * 82 * k + .5f) : 0;
                float R = v < .33f ? mix(40, 100, v * 3) : v < .66f ? mix(100, 10, (v - .33f) * 3) : mix(10, 191, (v - .66f) * 3), G = v < .33f ? mix(130, 210, v * 3) : v < .66f ? mix(210, 132, (v - .33f) * 3) : mix(132, 90, (v - .66f) * 3);
                for (int i = 0; i < 3; i++) c[i] = mix(c[i], 255, ring * .07f);
                c[0] = mix(c[0], R, ring * lit); c[1] = mix(c[1], G, ring * lit); c[2] = mix(c[2], v < .66f ? 255 : 246, ring * lit);
            }
            int lx = x - LX * k, n = LOGO * k; float ly = y - LY * k + lift; int iy = ly < 0 ? -1 : (int)ly;
            if (lx >= 0 && iy >= 0 && lx < n && iy < n - 1) {
                const u8 *p = logo + (iy * n + lx) * 4, *q = p + n * 4; float f = ly - iy; u8 m[4]; for (int i = 0; i < 4; i++) m[i] = mix(p[i], q[i], f) + .5f;
                over(c, m, 1);
            }
            int ty = y - TY * k, sy = y - SY * k;
            if (ty >= 0 && ty < TH * k) over(c, text + (ty * W * k + x) * 4, 1);
            if (sy >= 0 && sy < SH * k) {
                int size = W * k * SH * k * 4; const u8 *a = steps + from * size + (sy * W * k + x) * 4, *b = steps + to * size + (sy * W * k + x) * 4; u8 m[4]; for (int i = 0; i < 4; i++) m[i] = mix(a[i], b[i], fade) + .5f;
                over(c, m, shown);
            }
            float bx = (x + .5f) / k - BX, by = (y + .5f) / k - BY;
            if (bx > -1 && by > -1 && bx < BW + 1 && by < BH + 1) {
                float q = BH / 2.f, nx = bx < q ? q - bx : bx > BW - q ? bx - BW + q : 0, ny = by - q, a = clamp((q - root(nx * nx + ny * ny)) * k + .5f) * shown, u = bx / BW;
                float v = clamp((u - mid + half) / (2 * half)), f = u < mid - half || u > mid + half ? 0 : v < .66f ? smooth(v / .4f) : smooth((1 - v) / .34f);
                for (int i = 0; i < 3; i++) c[i] = mix(c[i], 160, a * .20f);
                c[0] = mix(c[0], mix(10, 100, v), a * f); c[1] = mix(c[1], mix(132, 210, v), a * f); c[2] = mix(c[2], 255, a * f);
            }
            frame[y * W * k + x] = pixel(c);
        }
    }
}
#ifndef HOST
static double now(void) { i64 t[2]; sc(CLOCK, 1, (i64)t, 0, 0); return t[0] + t[1] / 1e9; }
static void rest(double s) { if (s > 0) { i64 t[2] = {(i64)s, (i64)((s - (i64)s) * 1e9)}; sc(NANOSLEEP, (i64)t, 0, 0, 0); } }

#define SPLASH_SECONDS 240
static void animate(void) {
    static struct fix f, g; static struct var v; int fd = -1, tty = -1, k = 0; double begin = now(), first = -1, looked = -1;
    int repaint = 0, from = 0, to = 0, slice = 0; double changed = -9;
    for (;;) {
        double t = now();
        if (t - begin > SPLASH_SECONDS) break;                                 // something hangs: show the messages
        if (tty < 0) tty = sc(OPEN, (i64)"/osstudio/dev/tty1", 02 | 0400, 0, 0);
        if (tty >= 0) {                                                        // KD_GRAPHICS: no text on the first console; systemd resets it
            int mode = 1;
            if (sc(IOCTL, tty, 0x4B3B, (i64)&mode, 0) < 0) { sc(CLOSE, tty, 0, 0, 0); tty = -1; continue; }   // hung up by a new login
            if (mode != 1) { sc(IOCTL, tty, 0x4B3A, 1, 0); repaint = 1; looked = -1; }
        }
        if (fd < 0 || t - looked > .3) {                                       // the graphics driver may take over at any time
            int n = sc(OPEN, (i64)"/osstudio/dev/fb0", 02, 0, 0); looked = t;
            if (n < 0) { if (fd >= 0) sc(CLOSE, fd, 0, 0, 0); fd = -1; rest(.03); continue; }
            struct var w; if (sc(IOCTL, n, 0x4602, (i64)&g, 0) < 0 || sc(IOCTL, n, 0x4600, (i64)&w, 0) < 0 || w.bpp != 32) { sc(CLOSE, n, 0, 0, 0); rest(.1); continue; }
            int same = fd >= 0 && f.smem == g.smem && f.line == g.line && v.xres == w.xres && v.yres == w.yres;
            for (int i = 0; i < 16; i++) if (f.id[i] != g.id[i]) same = 0;
            if (fd >= 0) sc(CLOSE, fd, 0, 0, 0);
            fd = n;
            if (!same || repaint) { repaint = 0;
                f = g; v = w; int q = v.yres >= 1400 ? 2 : 1;
                if (q != k) { k = q; prepare(k); }
                if (v.xres > 8192) v.xres = 8192;
                for (u32 y = 0; y < v.yres; y++) { backline(t, y, v.xres, v.yres); sc(PWRITE, fd, (i64)line, v.xres * 4, (i64)y * f.line); }
            }
        }
        // The running system leaves a mark in /dev for every step that it has reached (autorun, start.sh).
        int reached = sc(ACCESS, (i64)"/osstudio/dev/osstudio-bereit", 0, 0, 0) == 0 ? 2 : sc(ACCESS, (i64)"/osstudio/dev/osstudio-geraete", 0, 0, 0) == 0 ? 1 : 0;
        if (reached > to) { from = to; to = reached; changed = t; }
        if (first < 0) first = t;
        shown = smooth((t - first) / .8f);
        draw(k, t, v.xres, v.yres, from, to, smooth((t - changed) / .35f));
        i64 ox = ((i64)v.xres - W * k) / 2, oy = ((i64)v.yres - H * k) / 2; int skip = ox < 0 ? -ox : 0;
        for (int y = 0; y < H * k; y++) {
            i64 at = oy + y; if (at < 0 || at >= v.yres) continue;
            if (sc(PWRITE, fd, (i64)(frame + y * W * k + skip), (W * k - 2 * skip) * 4, at * f.line + (ox + skip) * 4) < 0) { looked = -1; break; }
        }
        slice = (slice + 1) % 6;                                               // the slow colours outside the middle: every sixth line per picture
        for (int y = slice; y < (int)v.yres; y += 6) {
            int inside = y >= oy && y < oy + H * k; i64 left = ox < 0 ? 0 : ox, right = ox + W * k;
            backline(t, y, v.xres, v.yres);
            if (!inside) sc(PWRITE, fd, (i64)line, v.xres * 4, (i64)y * f.line);
            else { sc(PWRITE, fd, (i64)line, left * 4, (i64)y * f.line); if (right < v.xres) sc(PWRITE, fd, (i64)(line + right), (v.xres - right) * 4, (i64)y * f.line + right * 4); }
        }
        rest(1 / 30. - (now() - t));
    }
    if (tty >= 0) sc(IOCTL, tty, 0x4B3A, 0, 0);
}

/// The same picture on the background of the X server, until the program covers it. Speaks just enough X11 for that.
static int all(int n, int fd, void *p, u64 len) { u8 *d = p; while (len) { i64 r = sc(n, fd, (i64)d, len, 0); if (r <= 0) return 0; d += r; len -= r; } return 1; }
static void image(int fd, u32 root, u32 gc, const u32 *data, int w, int h, int x, int y) {
    u32 q[6] = {72 | 2 << 8 | (u32)(6 + w * h) << 16, root, gc, (u32)w | (u32)h << 16, (x & 0xffff) | (u32)y << 16, 24 << 8};
    if (!all(WRITE, fd, q, 24) || !all(WRITE, fd, (void *)data, (u64)w * h * 4)) sc(EXIT, 0, 0, 0, 0);
}
static void on_x(void) {
    static struct { unsigned short kind; char path[108]; } name = {1, "/tmp/.X11-unix/X0"}; static u8 in[65536 * 4]; static u32 part[W * 2 * 60];
    int fd = sc(SOCKET, 1, 1, 0, 0); if (sc(CONNECT, fd, (i64)&name, 20, 0) < 0) return;
    unsigned short hello[6] = {'l', 11, 0, 0, 0, 0}; if (!all(WRITE, fd, hello, 12) || !all(READ, fd, in, 8) || in[0] != 1) return;
    if (!all(READ, fd, in + 8, *(unsigned short *)(in + 6) * 4)) return;
    u8 *s = in + 40 + (*(unsigned short *)(in + 24) + 3) / 4 * 4 + in[29] * 8; u32 root = *(u32 *)s, gc = *(u32 *)(in + 12); int w = *(unsigned short *)(s + 20), h = *(unsigned short *)(s + 22);
    if (s[38] != 24 || w > 8192 || w < W || h < H) return;
    u32 make[4] = {55 | 4 << 16, gc, root, 0}; all(WRITE, fd, make, 16);
    int k = h >= 1400 ? 2 : 1, ox = (w - W * k) / 2, oy = (h - H * k) / 2, slice = 0; double begin = now(); prepare(k);
    for (int first = 1; now() - begin < 60; first = 0) {
        double t = now(); draw(k, t, w, h, 1, 2, smooth((t - begin) / .35f));
        for (int y = 0; y < H * k; y += 60) { int n = H * k - y < 60 ? H * k - y : 60; memcpy(part, frame + y * W * k, (u64)n * W * k * 4); image(fd, root, gc, part, W * k, n, ox, oy + y); }
        slice = (slice + 1) % 6;
        for (int y = first ? 0 : slice; y < h; y += first ? 1 : 6) {
            backline(t, y, w, h); if (y < oy || y >= oy + H * k) { image(fd, root, gc, line, w, 1, 0, y); continue; }
            if (ox) { image(fd, root, gc, line, ox, 1, 0, y); image(fd, root, gc, line + ox + W * k, w - ox - W * k, 1, ox + W * k, y); }
        }
        rest(1 / 30. - (now() - t));
    }
}
__attribute__((used)) void entry(i64 *sp) {
    i64 argc = sp[0]; char **argv = (char **)(sp + 1), **envp = argv + argc + 1;
#ifndef TEST
    if (sc(GETPID, 0, 0, 0, 0) != 1) { on_x(); sc(EXIT, 0, 0, 0, 0); }
    sc(MKDIR, (i64)"/osstudio", 0755, 0, 0); sc(MKDIR, (i64)"/osstudio/dev", 0755, 0, 0);
    { register i64 r8 __asm__("r8") = 0; i64 r; register i64 r10 __asm__("r10") = 0;
      __asm__ volatile("syscall" : "=a"(r) : "a"((i64)MOUNT), "D"("dev"), "S"("/osstudio/dev"), "d"("devtmpfs"), "r"(r10), "r"(r8) : "rcx", "r11", "memory"); }
    if (sc(FORK, 0, 0, 0, 0) == 0) { sc(SETSID, 0, 0, 0, 0); animate(); sc(EXIT, 0, 0, 0, 0); }
    argv[0] = "/init"; sc(EXECVE, (i64)"/init", (i64)argv, (i64)envp, 0);
#else
    animate();
#endif
    sc(EXIT, 1, 0, 0, 0);
}
__asm__(".global _start\n_start: xor %rbp,%rbp\n mov %rsp,%rdi\n and $-16,%rsp\n call entry\n");
#endif
