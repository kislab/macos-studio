// OSStudio Revive start animation. Runs as the very first program (rdinit): draws on the framebuffer in the background and
// hands over to SystemRescue's own /init. Static, no libc. Build: scripts in this folder (build.sh).
typedef unsigned char u8; typedef unsigned int u32; typedef unsigned long u64; typedef long i64;
static inline i64 sc(i64 n, i64 a, i64 b, i64 c, i64 d) {
    i64 r; register i64 r10 __asm__("r10") = d;
    __asm__ volatile("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c), "r"(r10) : "rcx", "r11", "memory"); return r;
}
enum { WRITE = 1, OPEN = 2, CLOSE = 3, IOCTL = 16, PWRITE = 18, NANOSLEEP = 35, FORK = 57, EXECVE = 59, EXIT = 60, MKDIR = 83, SETSID = 112, MOUNT = 165, CLOCK = 228 };
void *memset(void *p, int v, u64 n) { u8 *d = p; while (n--) *d++ = v; return p; }
void *memcpy(void *p, const void *q, u64 n) { u8 *d = p; const u8 *s = q; while (n--) *d++ = *s++; return p; }
#define ART(n, f) __asm__(".section .rodata\n.global " #n "\n" #n ":\n.incbin \"" f "\"\n.previous"); extern const u8 n[];
ART(logo1, "logo1.raw") ART(logo2, "logo2.raw") ART(text1, "text1.raw") ART(text2, "text2.raw")

struct fix { char id[16]; u64 smem; u32 len, type, aux, visual; unsigned short xs, ys, yw; u32 line; u64 mmio; u32 mlen, accel; unsigned short cap, res[2]; };
struct var { u32 xres, yres, xv, yv, xo, yo, bpp, rest[33]; };
enum { W = 440, H = 400, LOGO = 112, LX = (W - LOGO) / 2, LY = 78, TW = 260, TH = 40, TX = (W - TW) / 2, TY = 246, BW = 240, BX = (W - BW) / 2, BY = 312, BH = 4 };
#define BG 50.f, 50.f, 50.f
static float halo[W * H * 4], dist[LOGO * LOGO * 4], along[LOGO * LOGO * 4], ringa[W * H * 4], ringt[W * H * 4];   // ring: coverage and angle (0..1)
static u32 frame[W * H * 4];

static float root(float x) { __asm__("sqrtss %0, %0" : "+x"(x)); return x; }
static float clamp(float x) { return x < 0 ? 0 : x > 1 ? 1 : x; }
static float smooth(float x) { x = clamp(x); return x * x * (3 - 2 * x); }
static float mix(float a, float b, float t) { return a + (b - a) * t; }
static float wave(float t) { t -= (int)t; t = t < .5f ? t * 2 : 2 - t * 2; return smooth(t); }   // 0..1..0

static void prepare(int k) {
    static const float P[6][2] = {{47,84},{63,84},{72,66},{85,103},{94,84},{121,84}};
    float len[6] = {0};
    for (int i = 1; i < 6; i++) { float x = P[i][0] - P[i-1][0], y = P[i][1] - P[i-1][1]; len[i] = len[i-1] + root(x*x + y*y); }
    int n = LOGO * k;
    for (int y = 0; y < n; y++) for (int x = 0; x < n; x++) {
        float px = (x + .5f) / k * 1.5f, py = (y + .5f) / k * 1.5f, best = 1e9, at = 0;
        for (int i = 1; i < 6; i++) {
            float ax = P[i-1][0], ay = P[i-1][1], bx = P[i][0] - ax, by = P[i][1] - ay, t = clamp(((px - ax) * bx + (py - ay) * by) / (bx * bx + by * by));
            float dx = px - ax - bx * t, dy = py - ay - by * t, d = root(dx * dx + dy * dy);
            if (d < best) { best = d; at = len[i-1] + (len[i] - len[i-1]) * t; }
        }
        dist[y * n + x] = best; along[y * n + x] = at / len[5];
    }
    for (int y = 0; y < H * k; y++) for (int x = 0; x < W * k; x++) {
        float dx = (x + .5f) / k - W / 2.f, dy = (y + .5f) / k - (LY + LOGO / 2.f), d = clamp(1 - root(dx * dx + dy * dy) / 190.f);
        halo[y * W * k + x] = d * d * (3 - 2 * d);
        float r = root(dx * dx + dy * dy), e = r > 82 ? r - 82 : 82 - r;
        ringa[y * W * k + x] = clamp((2.f - e) * k + .5f);
        float ax = dx < 0 ? -dx : dx, ay = dy < 0 ? -dy : dy, q = ax > ay ? ay / ax : ax / (ay + 1e-6f), a = q * (.9724f - .1919f * q * q) / 6.2832f;   // atan, in turns
        if (ay > ax) a = .25f - a;
        if (dx < 0) a = .5f - a;
        if (dy < 0) a = 1 - a;
        ringt[y * W * k + x] = a >= 1 ? 0 : a;
    }
}
static void draw(int k, float t) {
    const u8 *logo = k == 2 ? logo2 : logo1, *text = k == 2 ? text2 : text1;
    float in = smooth(t / .5f), turn = t * 220 / 360, glow = .16f + .14f * wave(t / 2.f), head = t / 2.f; head -= (int)head; head = head * 1.7f - .1f;
    float s = t / 1.5f; s -= (int)s; float mid = mix(-.25f, 1.25f, smooth(s)), half = .20f; u32 seed = 7;
    for (int y = 0; y < H * k; y++) for (int x = 0; x < W * k; x++) {
        float c[3] = {BG}, h = halo[y * W * k + x] * glow; seed = seed * 1664525 + 1013904223;
        float grain = (seed >> 24) / 255.f - .5f;                               // hides banding in the glow
        c[0] = mix(c[0], 30, h) + (h > 0 ? grain : 0); c[1] = mix(c[1], 120, h) + (h > 0 ? grain : 0); c[2] = mix(c[2], 255, h) + (h > 0 ? grain : 0);
        float ring = ringa[y * W * k + x];
        if (ring > 0) {                                                         // turning arc with a colour run, as at the start of OS Studio
            float u = ringt[y * W * k + x] - turn; u -= (int)u; if (u < 0) u += 1;
            float v = clamp(u / .32f), lit = u < .32f ? smooth(v * 2.2f) * clamp((.32f - u) * 6.28f * 82 * k + .5f) : 0;
            float r = v < .33f ? mix(40, 100, v * 3) : v < .66f ? mix(100, 10, (v - .33f) * 3) : mix(10, 191, (v - .66f) * 3), g = v < .33f ? mix(130, 210, v * 3) : v < .66f ? mix(210, 132, (v - .33f) * 3) : mix(132, 90, (v - .66f) * 3);
            for (int i = 0; i < 3; i++) c[i] = mix(c[i], 255, ring * in * .07f);
            c[0] = mix(c[0], r, ring * lit * in); c[1] = mix(c[1], g, ring * lit * in); c[2] = mix(c[2], v < .66f ? 255 : 246, ring * lit * in);
        }
        int lx = x - LX * k, ly = y - LY * k, n = LOGO * k;
        if (lx >= 0 && ly >= 0 && lx < n && ly < n) {
            const u8 *p = logo + (ly * n + lx) * 4; float a = p[3] / 255.f, d = dist[ly * n + lx], q = along[ly * n + lx];
            for (int i = 0; i < 3; i++) c[i] = c[i] * (1 - a) + p[i];               // already there from the boot picture
            float line = clamp((3.f - d) * k / 1.5f + .5f), behind = head - q, lit = behind < 0 ? clamp(1 + behind / .03f) : clamp(1 - behind / .75f);
            float g = d < 13 ? (1 - d / 13) * (1 - d / 13) * .55f * lit * a : 0; line *= mix(.28f, 1, lit); g = g > line ? g : line; g *= in;
            for (int i = 0; i < 3; i++) c[i] = mix(c[i], 255, g);
        }
        int tx = x - TX * k, ty = y - TY * k;
        if (tx >= 0 && ty >= 0 && tx < TW * k && ty < TH * k) { float a = text[ty * TW * k + tx] / 255.f * .94f * in; for (int i = 0; i < 3; i++) c[i] = mix(c[i], 255, a); }
        float bx = (x + .5f) / k - BX, by = (y + .5f) / k - BY;
        if (bx > -1 && by > -1 && bx < BW + 1 && by < BH + 1) {
            float r = BH / 2.f, nx = bx < r ? r - bx : bx > BW - r ? bx - BW + r : 0, ny = by - r, a = clamp((r - root(nx * nx + ny * ny)) * k + .5f) * in, u = bx / BW;
            float e = (u > mid ? u - mid : mid - u) - half, f = clamp(-e * BW * k / 4);  // sliding part with a soft edge
            float g = clamp((u - mid + half) / (2 * half));
            c[0] = mix(c[0], mix(78, mix(10, 100, g), f), a); c[1] = mix(c[1], mix(78, mix(132, 210, g), f), a); c[2] = mix(c[2], mix(80, 255, f), a);
        }
        u32 v = 0; for (int i = 0; i < 3; i++) v = v << 8 | (u32)(c[i] < 0 ? 0 : c[i] > 255 ? 255 : c[i] + .5f);
        frame[y * W * k + x] = v;
    }
}
static double now(void) { i64 t[2]; sc(CLOCK, 1, (i64)t, 0, 0); return t[0] + t[1] / 1e9; }
static void rest(double s) { if (s > 0) { i64 t[2] = {(i64)s, (i64)((s - (i64)s) * 1e9)}; sc(NANOSLEEP, (i64)t, 0, 0, 0); } }

#define SPLASH_SECONDS 240
static void animate(void) {
    static struct fix f, g; static struct var v; int fd = -1, tty = -1, k = 0; double start = now(), looked = -1;
    static u32 black[8192]; int repaint = 0;
    for (int i = 0; i < 8192; i++) black[i] = 50 << 16 | 50 << 8 | 50;
    for (;;) {
        double t = now();
        if (t - start > SPLASH_SECONDS) break;                                 // something hangs: show the messages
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
                for (u32 y = 0; y < v.yres; y++) sc(PWRITE, fd, (i64)black, (v.xres < 8192 ? v.xres : 8192) * 4, (i64)y * f.line);
            }
        }
        draw(k, t - start);
        i64 ox = ((i64)v.xres - W * k) / 2, oy = ((i64)v.yres - H * k) / 2; int skip = ox < 0 ? -ox : 0;
        for (int y = 0; y < H * k; y++) {
            i64 at = oy + y; if (at < 0 || at >= v.yres) continue;
            if (sc(PWRITE, fd, (i64)(frame + y * W * k + skip), (W * k - 2 * skip) * 4, at * f.line + (ox + skip) * 4) < 0) { looked = -1; break; }
        }
        rest(1 / 30. - (now() - t));
    }
    if (tty >= 0) sc(IOCTL, tty, 0x4B3A, 0, 0);
}
__attribute__((used)) void entry(i64 *sp) {
    i64 argc = sp[0]; char **argv = (char **)(sp + 1), **envp = argv + argc + 1;
#ifndef TEST
    sc(MKDIR, (i64)"/osstudio", 0755, 0, 0); sc(MKDIR, (i64)"/osstudio/dev", 0755, 0, 0);
    { register i64 r8 __asm__("r8") = 0; __asm__ volatile("" :: "r"(r8)); i64 r; register i64 r10 __asm__("r10") = 0;
      __asm__ volatile("syscall" : "=a"(r) : "a"((i64)MOUNT), "D"("dev"), "S"("/osstudio/dev"), "d"("devtmpfs"), "r"(r10), "r"(r8) : "rcx", "r11", "memory"); }
    if (sc(FORK, 0, 0, 0, 0) == 0) { sc(SETSID, 0, 0, 0, 0); animate(); sc(EXIT, 0, 0, 0, 0); }
    argv[0] = "/init"; sc(EXECVE, (i64)"/init", (i64)argv, (i64)envp, 0);
#else
    animate();
#endif
    sc(EXIT, 1, 0, 0, 0);
}
__asm__(".global _start\n_start: xor %rbp,%rbp\n mov %rsp,%rdi\n and $-16,%rsp\n call entry\n");
