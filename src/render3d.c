/**
 * Copyright (c) 2017 rxi
 *
 * This library is free software; you can redistribute it and/or modify it
 * under the terms of the MIT license. See LICENSE for details.
 */

/*
 * Software renderer for the maps in world3d.c. How it works, and why (see
 * also doc/engine3d.md):
 *
 * - Visibility: cells are visited in the order of their Manhattan distance
 *   from the camera, going from one to the next through the openings between
 *   them ("portals"). A ray through the grid gets one step further from the
 *   camera with every cell, so this is always front to back, without sorting.
 *   Each cell has a window, the part of the screen in which it can be seen.
 * - No overdraw: every row of the screen has a list of the spans which are
 *   still open. Polygons only draw into open spans and then close them.
 * - Sprites, models and water are see-through or not sorted with the walls.
 *   When their cell is reached, the spans open at that time are exactly where
 *   they are visible: these are saved and used for drawing them, back to
 *   front, once the walls are finished. No depth buffer is needed.
 * - Texture mapping is perspective correct. The camera doesn't roll, so floors
 *   and sprites have the same depth along a row and need one division per row.
 *   Other surfaces are divided every 16 pixels, but only where the error of a
 *   linear approximation would be visible.
 * - Light is interpolated between the corners of the cells and dithered, as
 *   are the texture coordinates; dithering costs nothing per pixel as it is
 *   done by alternating between two step sizes.
 */

#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <limits.h>

#include "vga.h"
#include "palette.h"
#include "render3d.h"

/* Nothing here depends on the exact order of floating point operations */
#pragma GCC optimize ("fast-math", "omit-frame-pointer")

#define NEAR        0.03f
#define MAX_ROWS    VGA_HEIGHT
#define MAX_COLS    VGA_WIDTH
#define MAX_SPANS   6000
#define MAX_TEXTURES 1024
#define MAX_MESHES  256
#define MAX_ITEMS   512
#define MAX_NODES   1024
#define ARENA_SIZE  32768

/* Affine mapping is used if it is off by less than 3/4 of a texel. The error at
 * the ends of a span is about du * (ratio of the depths - 1) / 4. In smaller
 * textures the texels are larger */
static const float maxError[] = { 0.75f * 4, 1.5f * 4, 3 * 4, 6 * 4 };

enum { FILL_OPAQUE, FILL_MASKED, FILL_BLEND };


/*
 * Tables
 */

/* These are used by the assembly code below. colormap: [light level][color],
 * blendmap: [color behind][color] */
pixel_t r3d_colormap[RENDER3D_LEVELS * 256] __attribute__((aligned(16)));
pixel_t r3d_blendmap[256 * 256] __attribute__((aligned(16)));
unsigned r3d_stepP[2], r3d_stepL[2], r3d_mask;
int r3d_blocks;

static int colormapCount;             /* Colors in the colormap so far */
static int shadeColor[3];
static unsigned char glowColor[256];
static unsigned char blendReady[256];
static pixel_t *nearestCache;         /* 32x32x32 colors, 0 if not known yet */
static int nearestCount;
static int filterEnabled = 1;
static int detailMode = 1;

static texture3d_t textures[MAX_TEXTURES];
static int textureCount = 1;          /* Texture 0 is "none" */
static mesh3d_t meshes[MAX_MESHES];
static int meshCount = 1;


static int nearestColor(int r, int g, int b) {
  /* The palette's color closest to the given one. Starts with the last result,
   * as similar colors are often looked up after each other: most others are
   * then ruled out by their green alone */
  static int last = 1;
  int i, best, bestDist, rgb[3], d;
  int count = palette_getCount();
  best = last < count ? last : 1;
  palette_idxToColor(best, rgb);
  d = rgb[1] - g; bestDist = d * d * 4;
  d = rgb[0] - r; bestDist += d * d * 3;
  d = rgb[2] - b; bestDist += d * d * 2;
  for (i = 1; i < count; i++) {
    int dist;
    palette_idxToColor(i, rgb);
    d = rgb[1] - g; dist = d * d * 4;
    if (dist >= bestDist) continue;
    d = rgb[0] - r; dist += d * d * 3;
    if (dist >= bestDist) continue;
    d = rgb[2] - b; dist += d * d * 2;
    if (dist < bestDist) {
      bestDist = dist;
      best = i;
      if (!dist) break;
    }
  }
  last = best;
  return best;
}


static int nearestCached(int r, int g, int b) {
  /* Less precise (5 bits per channel) but remembers the results */
  int key = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);
  if (!nearestCache) {
    nearestCache = malloc(32768);
    if (!nearestCache) return nearestColor(r, g, b);
    nearestCount = 0;
  }
  if (nearestCount != palette_getCount()) {
    memset(nearestCache, 0, 32768);
    nearestCount = palette_getCount();
  }
  if (!nearestCache[key]) nearestCache[key] = nearestColor(r, g, b);
  return nearestCache[key];
}


static void updateColormap(void) {
  /* Adds colors allocated since the last call. Existing entries are kept as
   * calculating them takes some time */
  int count = palette_getCount(), i, l, k, rgb[3];
  if (colormapCount == count) return;
  if (!colormapCount) {
    /* Transparent pixels in opaque textures */
    int black = nearestColor(shadeColor[0], shadeColor[1], shadeColor[2]);
    for (l = 0; l < RENDER3D_LEVELS; l++) r3d_colormap[l << 8] = black;
    colormapCount = 1;
  }
  for (i = colormapCount; i < count; i++) {
    palette_idxToColor(i, rgb);
    for (l = 0; l < RENDER3D_LEVELS; l++) {
      int c[3];
      if (glowColor[i] || l == RENDER3D_NORMAL) {
        r3d_colormap[(l << 8) + i] = i;
        continue;
      }
      for (k = 0; k < 3; k++) {
        c[k] = rgb[k] * l / RENDER3D_NORMAL;
        if (l < RENDER3D_NORMAL) {
          c[k] += shadeColor[k] * (RENDER3D_NORMAL - l) / RENDER3D_NORMAL;
        }
        if (c[k] > 255) c[k] = 255;
      }
      r3d_colormap[(l << 8) + i] = nearestColor(c[0], c[1], c[2]);
    }
  }
  colormapCount = count;
}


void render3d_setShade(int r, int g, int b) {
  /* The color surfaces without light fade to */
  shadeColor[0] = r;
  shadeColor[1] = g;
  shadeColor[2] = b;
  colormapCount = 0;
  memset(blendReady, 0, sizeof(blendReady));
}


void render3d_setGlow(int color, int enable) {
  int i, l;
  glowColor[color] = enable;
  if (color < colormapCount && enable) {
    for (l = 0; l < RENDER3D_LEVELS; l++) r3d_colormap[(l << 8) + color] = color;
  }
  for (i = 1; i < textureCount; i++) {
    texture3d_t *t = &textures[i];
    int x, y;
    if (!enable || t->glow) continue;
    for (y = 0; y < t->height && !t->glow; y++) {
      for (x = 0; x < t->width; x++) {
        if (t->mip[0][y * 256 + x] == color) { t->glow = 1; break; }
      }
    }
  }
}


void render3d_setFilter(int enable) {
  filterEnabled = enable;
}


void render3d_setDetail(int detail) {
  detailMode = detail;
}


/*
 * Textures and meshes
 */

static pixel_t *allocTexels(int width, int height) {
  /* Textures are stored in pages with rows of 256 pixels, so that the offset
   * of a texel is simply (v << 8) | u. Smaller ones are put side by side */
  static struct { pixel_t *page; int used; } shelf[9];
  int k = 0;
  pixel_t *res;
  while ((1 << k) < height) k++;
  if (!shelf[k].page || shelf[k].used + width > 256) {
    shelf[k].page = calloc(256, height);
    shelf[k].used = 0;
    if (!shelf[k].page) return NULL;
  }
  res = shelf[k].page + shelf[k].used;
  shelf[k].used += width;
  return res;
}


int render3d_newTexture(const image_t *img, int id, const char **err) {
  /* With an id, the picture of this texture is replaced */
  texture3d_t *t = &textures[id ? id : textureCount];
  int w = 8, h = 8, x, y, m;
  if (id) {
    if (img->width != t->width || img->height != t->height) {
      *err = "the image must have the size of the texture it replaces";
      return 0;
    }
  } else if (textureCount >= MAX_TEXTURES) {
    *err = "too many textures";
    return 0;
  }
  if (img->width > 256 || img->height > 256) {
    *err = "textures can't be larger than 256x256";
    return 0;
  }
  if (id) {
    t->glow = 0;
  } else {
    memset(t, 0, sizeof(*t));
    t->width = img->width;
    t->height = img->height;
    t->frame = textureCount;
  }
  while (w < img->width) w *= 2;
  while (h < img->height) h *= 2;

  for (m = 0; m < RENDER3D_MIPS; m++) {
    int mw = w >> m, mh = h >> m;
    if (!id) t->mip[m] = allocTexels(mw, mh);
    t->mask[m] = ((mh - 1) << 8) | (mw - 1);
    if (!t->mip[m]) { *err = "out of memory"; return 0; }
    for (y = 0; y < mh; y++) {
      for (x = 0; x < mw; x++) {
        int c = 0;
        if (m == 0) {
          if (x < img->width && y < img->height) {
            c = img->data[x + y * img->width];
            if (glowColor[c]) t->glow = 1;
          }
        } else {
          /* Average of four texels of the next larger size */
          pixel_t *src = t->mip[m - 1] + y * 512 + x * 2;
          int px[4] = { src[0], src[1], src[256], src[257] };
          int sum[3] = { 0, 0, 0 }, n = 0, i, rgb[3];
          for (i = 0; i < 4; i++) {
            if (!px[i]) continue;
            palette_idxToColor(px[i], rgb);
            sum[0] += rgb[0]; sum[1] += rgb[1]; sum[2] += rgb[2];
            n++;
            if (glowColor[px[i]]) c = px[i];
          }
          if (n < 2) c = 0;
          else if (px[0] == px[1] && px[0] == px[2] && px[0] == px[3]) c = px[0];
          else if (!c) c = nearestCached(sum[0] / n, sum[1] / n, sum[2] / n);
        }
        t->mip[m][x + y * 256] = c;
      }
    }
  }
  return id ? id : textureCount++;
}


int render3d_prepareBlend(int id) {
  /* Fills the parts of the blend table needed for drawing the texture
   * translucently: its colors in all light levels */
  texture3d_t *t = render3d_getTexture(id);
  int m, x, y, l, d;
  if (!t) return 0;
  updateColormap();
  for (m = 0; m < RENDER3D_MIPS; m++) {
    int w = (t->mask[m] & 0xff) + 1, h = (t->mask[m] >> 8) + 1;
    for (y = 0; y < h; y++) {
      for (x = 0; x < w; x++) {
        for (l = 0; l < RENDER3D_LEVELS; l++) {
          int c = r3d_colormap[(l << 8) + t->mip[m][x + y * 256]];
          int a[3], b[3];
          if (blendReady[c]) continue;
          blendReady[c] = 1;
          palette_idxToColor(c, a);
          for (d = 1; d < palette_getCount(); d++) {
            palette_idxToColor(d, b);
            r3d_blendmap[(d << 8) + c] =
              nearestCached((a[0] + b[0]) / 2, (a[1] + b[1]) / 2,
                            (a[2] + b[2]) / 2);
          }
          r3d_blendmap[c] = c;
        }
      }
    }
  }
  return 1;
}


texture3d_t *render3d_getTexture(int id) {
  return id > 0 && id < textureCount ? &textures[id] : NULL;
}


int render3d_newMesh(const mesh3d_t *mesh) {
  if (meshCount >= MAX_MESHES) return 0;
  meshes[meshCount] = *mesh;
  return meshCount++;
}


mesh3d_t *render3d_getMesh(int id) {
  return id > 0 && id < meshCount ? &meshes[id] : NULL;
}


void render3d_deinit(void) {
  int i;
  for (i = 1; i < meshCount; i++) {
    free(meshes[i].verts);
    free(meshes[i].faces);
  }
  meshCount = 1;
  free(nearestCache);
  nearestCache = NULL;
}


/*
 * Inner loops.
 *
 *   edi: destination, esi: texture, eax: number of pixels in the first block
 *   (1 to 16), r3d_blocks: number of blocks of 16 pixels following it
 *   ecx: texture coordinates, each 8.8 fixed point: v << 16 | u
 *   ebx: light, 8.8 fixed point
 *
 * The code for one pixel is repeated 16 times and entered in the middle. The
 * two steps added alternately differ by the dither pattern:
 *
 *   texel = tex[((ecx >> 16) & 0xff00 | (ecx >> 8) & 0xff) & r3d_mask];
 *   *dst++ = r3d_colormap[(ebx & 0xff00) | texel];
 *   ecx += r3d_stepP[i & 1]; ebx += r3d_stepL[i & 1];
 */

#define ASM_FETCH(i, k)\
  "_r3d_" k #i ":\n"\
  "movl %ecx, %edx\n"\
  "movb %bh, %ah\n"\
  "shrl $16, %edx\n"\
  "addl _r3d_stepL+4*((" #i "-1)&1), %ebx\n"\
  "movb %ch, %dl\n"\
  "addl _r3d_stepP+4*((" #i "-1)&1), %ecx\n"\
  "andl _r3d_mask, %edx\n"\
  "movb (%esi,%edx), %al\n"

#define ASM_OPAQUE(i) ASM_FETCH(i, "o")\
  "movb _r3d_colormap(%eax), %al\n"\
  "movb %al, " #i "(%edi)\n"

#define ASM_MASKED(i) ASM_FETCH(i, "m")\
  "testb %al, %al\n"\
  "jz 1f\n"\
  "movb _r3d_colormap(%eax), %al\n"\
  "movb %al, " #i "(%edi)\n"\
  "1:\n"

#define ASM_BLEND(i) ASM_FETCH(i, "b")\
  "movb _r3d_colormap(%eax), %al\n"\
  "movb " #i "(%edi), %ah\n"\
  "movb _r3d_blendmap(%eax), %al\n"\
  "movb %al, " #i "(%edi)\n"

#define ASM_16(m)\
  m(1) m(2) m(3) m(4) m(5) m(6) m(7) m(8)\
  m(9) m(10) m(11) m(12) m(13) m(14) m(15) m(16)

/* Jump table: the last n pixels of the 16 are drawn */
#define ASM_TABLE(k)\
  ".long 0, _r3d_" k "16, _r3d_" k "15, _r3d_" k "14\n"\
  ".long _r3d_" k "13, _r3d_" k "12, _r3d_" k "11, _r3d_" k "10\n"\
  ".long _r3d_" k "9, _r3d_" k "8, _r3d_" k "7, _r3d_" k "6\n"\
  ".long _r3d_" k "5, _r3d_" k "4, _r3d_" k "3, _r3d_" k "2\n"\
  ".long _r3d_" k "1\n"

#define ASM_FILL(name, k, m)\
  ".p2align 2\n"\
  "_r3d_tab_" k ":\n"\
  ASM_TABLE(k)\
  ".globl _" name "\n"\
  ".p2align 4\n"\
  "_" name ":\n"\
  "movl _r3d_tab_" k "(,%eax,4), %edx\n"\
  "xorl %eax, %eax\n"\
  "jmp *%edx\n"\
  ASM_16(m)\
  "decl _r3d_blocks\n"\
  "js 2f\n"\
  "addl $16, %edi\n"\
  "jmp _r3d_" k "1\n"\
  "2: ret\n"

asm(
  ".text\n"
  ASM_FILL("r3d_fillOpaque", "o", ASM_OPAQUE)
  ASM_FILL("r3d_fillMasked", "m", ASM_MASKED)
  ASM_FILL("r3d_fillBlend",  "b", ASM_BLEND)
);

void r3d_fillOpaque(void);
void r3d_fillMasked(void);
void r3d_fillBlend(void);

static void (*const fillFuncs[])(void) = {
  r3d_fillOpaque, r3d_fillMasked, r3d_fillBlend
};

static inline void fill(void (*func)(void), pixel_t *dst, const pixel_t *tex,
                        unsigned p, unsigned l, int n) {
  int a = ((n - 1) & 15) + 1, c = p, b = l;
  /* The first block's pixels are the last ones of 1(%edi) to 16(%edi) */
  pixel_t *d = dst + a - 17;
  r3d_blocks = (n - 1) >> 4;
  asm volatile("call *%[func]"
               : "+a"(a), "+b"(b), "+c"(c), "+D"(d)
               : "S"(tex), [func] "m"(func)
               : "edx", "memory", "cc");
}

static inline void fillBlocks(void (*func)(void), pixel_t *dst,
                              const pixel_t *tex, unsigned p, unsigned l) {
  /* Only whole blocks of 16 pixels; `dst` is one pixel before the first and
   * r3d_blocks has to be set */
  int a = 16, c = p, b = l;
  asm volatile("call *%[func]"
               : "+a"(a), "+b"(b), "+c"(c), "+D"(dst)
               : "S"(tex), [func] "m"(func)
               : "edx", "memory", "cc");
}


/*
 * Maths
 */

static inline int toInt(float x) {
  /* Rounds to nearest: far cheaper than a cast, which has to change the
   * FPU's rounding mode */
  int res;
  asm("fistpl %0" : "=m"(res) : "t"(x) : "st");
  return res;
}

static inline int mulHigh(int a, int b) {
  return ((long long) a * b) >> 32;
}

static int reciprocal[MAX_COLS + 1];  /* 2^32 / n */


/* Value which is linear on the screen: o + x * dx + y * dy */
typedef struct { float o, x, y; } grad_t;

/* Texture mapping of a plane: 1/z, u/z and v/z with u and v in texels */
typedef struct {
  grad_t i, u, v;
  float key;
  int stamp;
  float mipScale;                     /* See selectMip() */
} plane_t;

typedef struct { float x, y, z; } vert_t;   /* In view space, z is the depth */

static struct {
  world3d_t *world;
  pixel_t *buf;                       /* Top left pixel of the view */
  int pitch;                          /* Pixels per row of the buffer */
  int width, height;
  int stamp;
  float x, y, z;                      /* Camera */
  float fwd[3], right[3], up[3];
  float sina, cosa, sinp, cosp;
  float fx, fy, ifx, ify, cx, cy;
  float fx16, fy16, cx16, cy16;       /* For 28.4 fixed point */
  int basex, basey;                   /* Texture coordinates are relative to this */
  float torch, fog;
  float mipz[RENDER3D_MIPS];
} view;


static void setGradient(grad_t *g, float x, float y, float z) {
  /* (x, y, z) dot the view ray through a pixel, as function of the pixel */
  float a = x * view.fwd[0] + y * view.fwd[1] + z * view.fwd[2];
  g->x = (x * view.right[0] + y * view.right[1]) * view.ifx;
  g->y = -(x * view.up[0] + y * view.up[1] + z * view.up[2]) * view.ify;
  g->o = a - g->x * view.cx - g->y * view.cy;
}


static void setPlane(plane_t *p, const float *o, const float *s, const float *t) {
  /* Mapping of a plane through `o` (relative to the camera, where u = v = 0)
   * with the directions `s` and `t` for one texel along u and v */
  float nx = s[1] * t[2] - s[2] * t[1];
  float ny = s[2] * t[0] - s[0] * t[2];
  float nz = s[0] * t[1] - s[1] * t[0];
  float d = o[0] * nx + o[1] * ny + o[2] * nz;
  if (fabsf(d) < 1e-9f) d = 1e-9f;
  d = 1 / d;
  setGradient(&p->i, nx * d, ny * d, nz * d);
  setGradient(&p->u, (t[1] * o[2] - t[2] * o[1]) * d,
                     (t[2] * o[0] - t[0] * o[2]) * d,
                     (t[0] * o[1] - t[1] * o[0]) * d);
  setGradient(&p->v, (o[1] * s[2] - o[2] * s[1]) * d,
                     (o[2] * s[0] - o[0] * s[2]) * d,
                     (o[0] * s[1] - o[1] * s[0]) * d);
  p->mipScale = 0;
}


/*
 * Open spans of each row
 */

typedef struct { short x0, x1; short next; } span_t;

static span_t spans[MAX_SPANS];
static short rowSpans[MAX_ROWS];      /* First span of each row or -1 */
static int freeSpan, spanCount;
static int openRows;                  /* Rows which still have open spans */


static void initSpans(void) {
  int y;
  for (y = 0; y < view.height; y++) {
    spans[y].x0 = 0;
    spans[y].x1 = view.width;
    spans[y].next = -1;
    rowSpans[y] = y;
  }
  spanCount = view.height;
  freeSpan = -1;
  openRows = view.height;
}


static int windowOpen(int x0, int y0, int x1, int y1) {
  /* Is anything within the rectangle still open? */
  int y, s;
  for (y = y0; y < y1; y++) {
    for (s = rowSpans[y]; s >= 0; s = spans[s].next) {
      if (spans[s].x0 >= x1) break;
      if (spans[s].x1 > x0) return 1;
    }
  }
  return 0;
}


/* Saved spans: for each row from y0 to y1 the number of spans followed by
 * their start and end */
static short arena[ARENA_SIZE];
static int arenaUsed;


static int saveSpans(int x0, int y0, int x1, int y1) {
  /* Returns the position in the arena or -1 if nothing is visible */
  int start = arenaUsed, p = start, y, s, any = 0;
  for (y = y0; y < y1; y++) {
    int count = p++;
    if (p > ARENA_SIZE - MAX_COLS) return -1;
    arena[count] = 0;
    for (s = rowSpans[y]; s >= 0; s = spans[s].next) {
      int a = spans[s].x0, b = spans[s].x1;
      if (a >= x1) break;
      if (b <= x0) continue;
      arena[p++] = a > x0 ? a : x0;
      arena[p++] = b < x1 ? b : x1;
      arena[count]++;
      any = 1;
    }
  }
  if (!any) return -1;
  arenaUsed = p;
  return start;
}


/*
 * Drawing spans
 */

typedef struct { unsigned p, dp; int l, dl; } dither_t;

/* The polygon being drawn */
static struct {
  plane_t *plane;
  texture3d_t *tex;
  void (*func)(void);
  int mode;
  int flatRows;                       /* Same depth along a row */
  int offsetu, offsetv;               /* Of the texture, 16.16 */
  /* Light at the origin u0, v0 (16.16) and its change per tile along u, v and
   * both, all 8.8 */
  int light, lightu, lightv, lightuv, u0, v0;
  int evenLight;
  int canSkip;                        /* Black if there is no light */
  /* The current row */
  int y;
  pixel_t *dst;
  const dither_t *dither;
  float ri, ru, rv;                   /* The plane's values at pixel 0 */
  int mip;                            /* -1: differs within the polygon */
  int shift;                          /* From 16.16 to 8.8 in this mip level */
  const pixel_t *texels;
  int ready, depth, u, v;             /* Only if flatRows */
  int du, dv;                         /* Change per pixel, 16.16 */
  unsigned step;                      /* The same packed as for the inner loop */
} poly;


static inline int clampLight(int l) {
  if (l < 0) return 0;
  return l > RENDER3D_LIGHT_MAX ? RENDER3D_LIGHT_MAX : l;
}


static inline int cellLight(int u, int v) {
  /* Bilinear interpolation between the corners of the cell, relative to
   * poly.light */
  int fu = (u - poly.u0) >> 10, fv = (v - poly.v0) >> 10;
  if (!poly.lightuv) return (poly.lightu * fu + poly.lightv * fv) >> 12;
  return (poly.lightu * fu + (poly.lightv + ((poly.lightuv * fu) >> 12)) * fv) >> 12;
}


static inline void setEven(void) {
  /* Differences of less than a quarter of a level can't be seen */
  poly.evenLight = abs(poly.lightu) + abs(poly.lightv) + abs(poly.lightuv) < 64;
}


static inline int depthLight(float iz, float z) {
  /* The light carried by the player and the fog */
  if (iz > 2) iz = 2;
  return toInt(view.torch * iz - view.fog * z);
}


static inline int isLess(float a, float b) {
  /* For positive numbers: comparing them as integers is several times faster
   * than with the FPU */
  union { float f; int i; } x, y;
  x.f = a;
  y.f = b;
  return x.i < y.i;
}


static inline int selectMip(float z) {
  if (isLess(z, view.mipz[0])) return 0;
  if (isLess(z, view.mipz[1])) return 1;
  return isLess(z, view.mipz[2]) ? 2 : 3;
}


/* 2x2 dither patterns for the light and (in 1/256 texels) for the texture
 * coordinates, which approximates bilinear filtering */
static const int ditherLight[2][2] = { { 0, 128 }, { 192, 64 } };
static const int ditherU[2][2] = { { -64, 0 }, { 64, -128 } };
static const int ditherV[2][2] = { { -128, 64 }, { 0, -64 } };

/* The same for a pixel [y & 1][x & 1] as offset to its values, and the
 * difference to the pixels next to it */
static dither_t dither[2][2];


static void initDither(void) {
  int x, y;
  for (y = 0; y < 2; y++) {
    for (x = 0; x < 2; x++) {
      dither[y][x].l = ditherLight[y][x];
      dither[y][x].dl = ditherLight[y][x ^ 1] - ditherLight[y][x];
      dither[y][x].p = filterEnabled ? ditherV[y][x] * 65536 + ditherU[y][x] : 0;
      dither[y][x].dp = filterEnabled ?
        (ditherV[y][x ^ 1] - ditherV[y][x]) * 65536 +
        ditherU[y][x ^ 1] - ditherU[y][x] : 0;
    }
  }
}


static inline void setSteps(unsigned p, int dl, const dither_t *d) {
  /* `d` belongs to the position for which step 0 is used */
  r3d_stepL[0] = dl + d->dl;
  r3d_stepL[1] = dl - d->dl;
  r3d_stepP[0] = p + d->dp;
  r3d_stepP[1] = p - d->dp;
}


static inline unsigned pack(int u, int v) {
  return ((unsigned) v << 16) + (u & 0xffff);
}


static void drawRun(int x, int n, int u, int v, int l0, int l1) {
  /* A span with linear texture coordinates and light, using poly.du, poly.dv
   * and poly.step */
  const dither_t *d = &poly.dither[x & 1];
  int shift = poly.shift, k, dl = 0;
  pixel_t *dst = poly.dst + x;

  if (l0 != l1) {
    dl = mulHigh((l1 - l0) << 8, reciprocal[n]);
  } else if (!l0 && poly.canSkip) {
    memset(dst, r3d_colormap[0], n);
    return;
  }
  u += poly.offsetu;
  v += poly.offsetv;
  /* Start again every 32 pixels as the steps only have 8 bits after the
   * point */
  k = ((n - 1) & 31) + 1;
  setSteps(poly.step, dl >> 8, &poly.dither[(x + k) & 1]);
  fill(poly.func, dst, poly.texels, pack(u >> shift, v >> shift) + d->p,
       l0 + d->l, k);
  if (n > k) {
    l0 <<= 8;
    do {
      dst += k; n -= k; u += poly.du * k; v += poly.dv * k; l0 += dl * k;
      d = &poly.dither[(dst - poly.dst) & 1];
      k = 32;
      fill(poly.func, dst, poly.texels, pack(u >> shift, v >> shift) + d->p,
           (l0 >> 8) + d->l, k);
    } while (n > k);
  }
}


static inline void setMipLevel(int mip) {
  poly.shift = 8 + mip;
  poly.texels = poly.tex->mip[mip];
  r3d_mask = poly.tex->mask[mip];
}


static void drawFlatSpan(int x, int n) {
  /* The depth is the same in the whole row: linear mapping is exact */
  int u, v, l0, l1;
  if (!poly.ready) {
    /* First span of the polygon in this row */
    const plane_t *p = poly.plane;
    float iz = poly.ri, z, m;
    int mip;
    if (iz < 1e-3f) iz = 1e-3f;
    z = 1 / iz;
    m = z * 65536;
    poly.ready = 1;
    poly.du = toInt(p->u.x * m);
    poly.dv = toInt(p->v.x * m);
    poly.u = toInt(poly.ru * m);
    poly.v = toInt(poly.rv * m);
    poly.depth = poly.light + depthLight(iz, z);
    /* Floors get narrower in the distance much faster than they get smaller:
     * use the average of both */
    mip = selectMip(p->mipScale ? z * (0.5f + z * p->mipScale) : z);
    setMipLevel(mip);
    poly.step = ((poly.dv >> poly.shift) << 16) + (poly.du >> poly.shift);
  }
  u = poly.u + x * poly.du;
  v = poly.v + x * poly.dv;
  if (poly.evenLight) {
    l0 = l1 = clampLight(poly.depth);
  } else {
    l0 = clampLight(poly.depth + cellLight(u, v));
    l1 = clampLight(poly.depth + cellLight(u + poly.du * n, v + poly.dv * n));
  }
  drawRun(x, n, u, v, l0, l1);
}


static void drawBentSpan(int x, int n, int step) {
  /* Perspective correction every 16 pixels or, if `step` is larger than 4,
   * after a larger power of two. Texture coordinates are 8.8 fixed point and
   * in texels of the reduced texture here */
  const plane_t *p = poly.plane;
  const dither_t *d = &poly.dither[x & 1];
  float iz = poly.ri + x * p->i.x;
  float uz = poly.ru + x * p->u.x;
  float vz = poly.rv + x * p->v.x;
  float size = 1 << step, scale = 65536.0f / (1 << poly.shift);
  float di = p->i.x * size, du = p->u.x * size, dv = p->v.x * size, m;
  int u, v, u1, v1, l0, l1, l, dl, lu = 0, lx;
  int blocks = (1 << (step - 4)) - 1;
  unsigned base = d->p + pack(poly.offsetu >> poly.shift, poly.offsetv >> poly.shift);
  pixel_t *dst = poly.dst + x;

  if (iz < 1e-3f) iz = 1e-3f;
  m = 1 / iz;
  l = poly.light + depthLight(iz, m);
  m *= scale;
  u = toInt(uz * m);
  v = toInt(vz * m);
  {
    /* The span is a straight line on the texture, so the light between its
     * ends depends linearly on u; the light depending on the depth is close
     * to linear on the screen */
    float ie = iz + n * p->i.x, ze;
    int mip = poly.shift - 8;
    if (ie < 1e-3f) ie = 1e-3f;
    ze = 1 / ie;
    lx = poly.light + depthLight(ie, ze) - l;
    if (!poly.evenLight) {
      ze *= scale;
      u1 = toInt((uz + n * p->u.x) * ze);
      v1 = toInt((vz + n * p->v.x) * ze);
      dl = cellLight(u << (8 + mip), v << (8 + mip));
      l += dl;
      dl = cellLight(u1 << (8 + mip), v1 << (8 + mip)) - dl;
      u1 -= u;
      if (abs(u1) > 64) lu = (dl << 12) / u1;
      else lx += dl;
    }
    l0 = clampLight(l);
    lx = mulHigh(lx << 8, reciprocal[n]) << step >> 8;
  }

  while (n > 0) {
    int un, vn, du1, dv1;
    unsigned s;
    if (n < (1 << step)) {
      float k = n;
      iz += p->i.x * k; uz += p->u.x * k; vz += p->v.x * k;
      if (iz < 1e-3f) iz = 1e-3f;
      m = scale / iz;
      un = toInt(uz * m);
      vn = toInt(vz * m);
      du1 = un - u;
      dv1 = vn - v;
      l1 = clampLight(l + ((du1 * lu) >> 12) + lx);
      setSteps((mulHigh(dv1, reciprocal[n]) << 16) + mulHigh(du1, reciprocal[n]),
               mulHigh(l1 - l0, reciprocal[n]),
               &poly.dither[(dst - poly.dst + n) & 1]);
      fill(poly.func, dst, poly.texels, base + pack(u, v), l0 + d->l, n);
      return;
    }
    iz += di;
    uz += du;
    vz += dv;
    m = scale / iz;
    un = toInt(uz * m);
    vn = toInt(vz * m);
    du1 = un - u;
    dv1 = vn - v;
    l += ((du1 * lu) >> 12) + lx;
    l1 = clampLight(l);
    s = ((dv1 >> step) << 16) + (du1 >> step);
    dl = (l1 - l0) >> step;
    /* An even number of pixels: always the same dither pattern */
    setSteps(s, dl, d);
    r3d_blocks = blocks;
    fillBlocks(poly.func, dst - 1, poly.texels, base + pack(u, v), l0 + d->l);
    dst += 1 << step;
    n -= 1 << step;
    u = un;
    v = vn;
    l0 = l1;
  }
}


static void drawWallSpan(int x, int n) {
  /* The exact position in the middle of the span and the change there, which
   * takes a single division */
  const plane_t *p = poly.plane;
  float h = (n - 1) * 0.5f, xm = x + h, iz, z, um, vm, du, dv;
  int u, v, l0, l1, d;
  iz = poly.ri + xm * p->i.x;
  if (iz < 1e-3f) iz = 1e-3f;
  z = 1 / iz;
  um = (poly.ru + xm * p->u.x) * z;
  vm = (poly.rv + xm * p->v.x) * z;
  du = (p->u.x - um * p->i.x) * z;
  dv = (p->v.x - vm * p->i.x) * z;
  if (poly.mip < 0) setMipLevel(selectMip(z));
  if (n >= 4) {
    /* Is the texture bent too much? */
    float w = fabsf(p->i.x) * n, max = maxError[poly.shift - 8];
    float bend = (fabsf(du) + fabsf(dv)) * w * n;
    if (!isLess(bend + max * w, max * iz)) {
      /* The error grows with the square of the length: use the longest steps
       * for which it is small enough */
      int step = 4;
      if (n > 32) {
        bend *= 2048;
        max *= iz * (n * n);
        if (isLess(bend, max)) step = isLess(bend * 4, max) ? 6 : 5;
      }
      drawBentSpan(x, n, step);
      return;
    }
  }
  poly.du = toInt(du * 65536);
  poly.dv = toInt(dv * 65536);
  poly.step = ((poly.dv >> poly.shift) << 16) + (poly.du >> poly.shift);
  u = toInt((um - du * h) * 65536);
  v = toInt((vm - dv * h) * 65536);
  d = poly.light + depthLight(iz, z);
  if (poly.evenLight) {
    l0 = l1 = clampLight(d);
  } else {
    l0 = clampLight(d + cellLight(u, v));
    l1 = clampLight(d + cellLight(u + poly.du * n, v + poly.dv * n));
  }
  drawRun(x, n, u, v, l0, l1);
}


static int statPolys, statSpans, statPixels;

static inline void drawSpan(int x0, int x1) {
  statSpans++;
  statPixels += x1 - x0;
  if (poly.flatRows) drawFlatSpan(x0, x1 - x0); else drawWallSpan(x0, x1 - x0);
}


/*
 * Drawing polygons
 */

static int rowLeft[MAX_ROWS], rowRight[MAX_ROWS];
static int screenX[16], screenY[16];  /* 28.4 fixed point */
static float minInverse, maxInverse;  /* 1 / depth of the corners */


static inline void projectVertex(const vert_t *v, int i) {
  float iz = 1 / v->z;
  if (isLess(iz, minInverse)) minInverse = iz;
  if (isLess(maxInverse, iz)) maxInverse = iz;
  screenX[i] = toInt(view.cx16 + view.fx16 * v->x * iz);
  screenY[i] = toInt(view.cy16 - view.fy16 * v->y * iz);
}


static int projectPolygon(const vert_t *v, int n, float near, int *box) {
  /* Clips a polygon to the near plane, projects it to screenX/Y and limits
   * `box` to its bounds. Returns the number of corners, 0 if invisible */
  int i, count = 0, behind = 0, minx, miny, maxx, maxy;
  for (i = 0; i < n; i++) behind += v[i].z < near;
  if (behind == n) return 0;
  minInverse = 1e9f;
  maxInverse = 0;
  if (!behind) {
    for (i = 0; i < n; i++) projectVertex(&v[i], i);
    count = n;
  } else {
    for (i = 0; i < n; i++) {
      const vert_t *a = &v[i], *b = &v[i + 1 < n ? i + 1 : 0];
      if (a->z >= near) projectVertex(a, count++);
      if ((a->z < near) != (b->z < near)) {
        /* The edge is cut. Always calculated from the same side, so that both
         * polygons sharing an edge get the same point */
        vert_t c;
        float t;
        if (a->z < near) { const vert_t *tmp = a; a = b; b = tmp; }
        t = (a->z - near) / (a->z - b->z);
        c.x = a->x + (b->x - a->x) * t;
        c.y = a->y + (b->y - a->y) * t;
        c.z = near;
        projectVertex(&c, count++);
      }
    }
  }
  minx = maxx = screenX[0];
  miny = maxy = screenY[0];
  for (i = 1; i < count; i++) {
    int x = screenX[i], y = screenY[i];
    if (x < minx) minx = x; else if (x > maxx) maxx = x;
    if (y < miny) miny = y; else if (y > maxy) maxy = y;
  }
  minx >>= 4; miny >>= 4;
  maxx = (maxx >> 4) + 1; maxy = (maxy >> 4) + 1;
  if (minx > box[0]) box[0] = minx;
  if (miny > box[1]) box[1] = miny;
  if (maxx < box[2]) box[2] = maxx;
  if (maxy < box[3]) box[3] = maxy;
  return box[0] < box[2] && box[1] < box[3] ? count : 0;
}


static int scanEdges(int n, int *box) {
  /* Fills rowLeft/rowRight for the convex polygon in screenX/Y and limits
   * `box` to its rows. Returns 0 if it has no area */
  float area = 0;
  int i, y, top = INT_MAX, bottom = INT_MIN;
  for (i = 0; i < n; i++) {
    int k = i + 1 < n ? i + 1 : 0;
    area += (float) (screenX[k] - screenX[i]) * (float) (screenY[k] + screenY[i]);
    if (screenY[i] < top) top = screenY[i];
    if (screenY[i] > bottom) bottom = screenY[i];
  }
  if (fabsf(area) < 6) return 0;
  /* Rows whose centre is within the polygon */
  top = (top + 7) >> 4;
  bottom = (bottom + 7) >> 4;
  if (top > box[1]) box[1] = top;
  if (bottom < box[3]) box[3] = bottom;
  for (y = box[1]; y < box[3]; y++) {
    rowLeft[y] = box[2];
    rowRight[y] = box[0];
  }
  for (i = 0; i < n; i++) {
    int a = i, b = i + 1 < n ? i + 1 : 0, y0, y1, left, x, dx;
    float slope, fx, end;
    /* Edges going down are on the right of a clockwise polygon */
    left = area > 0;
    if (screenY[a] > screenY[b]) { int tmp = a; a = b; b = tmp; left = !left; }
    y0 = (screenY[a] + 7) >> 4;
    y1 = (screenY[b] + 7) >> 4;
    if (y0 < box[1]) y0 = box[1];
    if (y1 > box[3]) y1 = box[3];
    if (y0 >= y1) continue;
    slope = (float) (screenX[b] - screenX[a]) / (float) (screenY[b] - screenY[a]);
    fx = (screenX[a] + ((y0 << 4) + 8 - screenY[a]) * slope) * 0.0625f;
    /* Polygons are drawn slightly too large (1/16 pixel), which closes gaps
     * where edges of different lengths meet. It is hidden behind the closer
     * ones, as each pixel is drawn once */
    fx += left ? 0.4375f : 0.5625f;
    end = fx + slope * (y1 - y0);
    if (fabsf(slope) > 16000 || fabsf(fx) > 16000 || fabsf(end) > 16000) {
      /* Would overflow in fixed point */
      for (y = y0; y < y1; y++, fx += slope) {
        x = fx < box[0] ? box[0] : fx > box[2] ? box[2] : (int) fx;
        if (left) rowLeft[y] = x; else rowRight[y] = x;
      }
      continue;
    }
    x = toInt(fx * 65536);
    dx = toInt(slope * 65536);
    if (left) {
      for (y = y0; y < y1; y++, x += dx) {
        int xi = x >> 16;
        rowLeft[y] = xi < box[0] ? box[0] : xi;
      }
    } else {
      for (y = y0; y < y1; y++, x += dx) {
        int xi = x >> 16;
        rowRight[y] = xi > box[2] ? box[2] : xi;
      }
    }
  }
  return box[1] < box[3];
}


static void setRow(int y) {
  const plane_t *p = poly.plane;
  float fy = y + 0.5f;
  poly.y = y;
  poly.dst = view.buf + y * view.pitch;
  poly.dither = dither[y & 1];
  poly.ready = 0;
  poly.ri = p->i.o + p->i.y * fy + p->i.x * 0.5f;
  poly.ru = p->u.o + p->u.y * fy + p->u.x * 0.5f;
  poly.rv = p->v.o + p->v.y * fy + p->v.x * 0.5f;
}


static inline void nextRow(void) {
  const plane_t *p = poly.plane;
  poly.dither = dither[++poly.y & 1];
  poly.dst += view.pitch;
  poly.ready = 0;
  poly.ri += p->i.y;
  poly.ru += p->u.y;
  poly.rv += p->v.y;
}


static void setMip(void) {
  /* Most polygons need a single size of the texture */
  int a, b;
  if (poly.flatRows) return;
  a = selectMip(1 / minInverse);
  b = selectMip(1 / maxInverse);
  poly.mip = a == b ? a : -1;
  if (a == b) setMipLevel(a);
}


static void setTexture(int tex, int mode) {
  texture3d_t *t = render3d_getTexture(tex);
  if (!t) t = &textures[1];
  poly.tex = &textures[t->frame];
  poly.offsetu = t->offsetu;
  poly.offsetv = t->offsetv;
  poly.mode = mode;
  poly.func = fillFuncs[mode];
  poly.canSkip = mode == FILL_OPAQUE && !poly.tex->glow;
}


static void drawOpen(const vert_t *v, int n, const int *window) {
  /* Draws a polygon into the open spans and closes them */
  int box[4] = { window[0], window[1], window[2], window[3] }, y, count;
  count = projectPolygon(v, n, NEAR, box);
  if (!count || !scanEdges(count, box)) return;
  statPolys++;
  setMip();
  setRow(box[1]);
  for (y = box[1]; y < box[3]; y++, nextRow()) {
    int l = rowLeft[y], r = rowRight[y], prev = -1, s = rowSpans[y];
    if (s < 0 || l >= r) continue;
    /* Common case: it covers the end of the only span or all of it */
    if (spans[s].next < 0 && spans[s].x1 <= r && spans[s].x1 > l) {
      span_t *p = &spans[s];
      if (p->x0 < l) {
        drawSpan(l, p->x1);
        p->x1 = l;
      } else {
        drawSpan(p->x0, p->x1);
        rowSpans[y] = -1;
        openRows--;
        p->next = freeSpan;
        freeSpan = s;
      }
      continue;
    }
    while (s >= 0) {
      span_t *p = &spans[s];
      int next = p->next, a, b;
      if (p->x0 >= r) break;
      if (p->x1 <= l) { prev = s; s = next; continue; }
      a = p->x0 > l ? p->x0 : l;
      b = p->x1 < r ? p->x1 : r;
      drawSpan(a, b);
      if (a == p->x0) {
        if (b == p->x1) {
          /* Nothing left of it */
          if (prev < 0) {
            rowSpans[y] = next;
            if (next < 0) openRows--;
          } else {
            spans[prev].next = next;
          }
          p->next = freeSpan;
          freeSpan = s;
          s = next;
          continue;
        }
        p->x0 = b;
      } else if (b == p->x1) {
        p->x1 = a;
      } else {
        /* Split into two */
        int k = freeSpan;
        if (k >= 0) freeSpan = spans[k].next;
        else if (spanCount < MAX_SPANS) k = spanCount++;
        if (k >= 0) {
          spans[k].x0 = b;
          spans[k].x1 = p->x1;
          spans[k].next = next;
          p->next = k;
          p->x1 = a;
        }
        break;
      }
      prev = s;
      s = next;
    }
  }
}


static void drawSaved(const vert_t *v, int n, const int *window, int saved) {
  /* Draws a polygon where the saved spans of the window are */
  int box[4] = { window[0], window[1], window[2], window[3] }, y, count;
  const short *p = arena + saved;
  count = projectPolygon(v, n, NEAR, box);
  if (!count || !scanEdges(count, box)) return;
  statPolys++;
  setMip();
  for (y = window[1]; y < box[1]; y++) p += 1 + p[0] * 2;
  setRow(y);
  for (; y < box[3]; y++, nextRow()) {
    int k = *p++;
    for (; k > 0; k--, p += 2) {
      int a = p[0] > rowLeft[y] ? p[0] : rowLeft[y];
      int b = p[1] < rowRight[y] ? p[1] : rowRight[y];
      if (a < b) drawSpan(a, b);
    }
  }
}


/*
 * Cells
 */

/* View space x and horizontal distance of the grid points */
static struct { int stamp; float x, d; } grid[(WORLD3D_MAX_SIZE + 1) * (WORLD3D_MAX_SIZE + 1)];

/* Texture mappings of walls along grid lines and of floors by height */
static plane_t wallPlanes[2][WORLD3D_MAX_SIZE + 1];
static plane_t floorPlanes[16];
static plane_t tempPlane;

/* Things drawn after the walls */
typedef struct {
  short kind, cellx, celly, edge;
  int id;
  int box[4], saved;
} item_t;

enum { ITEM_OBJECT, ITEM_WATER, ITEM_DOOR };

static item_t items[MAX_ITEMS];
static int itemCount;

/* Lists of the objects in each cell */
static struct { short object, next; } nodes[MAX_NODES];
static int nodeCount;

static const int cornerX[4] = { 0, 1, 1, 0 };
static const int cornerY[4] = { 0, 0, 1, 1 };


static inline void toView(vert_t *v, float x, float y, float z) {
  /* From a position relative to the camera */
  float d = x * view.cosa + y * view.sina;
  v->x = y * view.cosa - x * view.sina;
  v->z = d * view.cosp + z * view.sinp;
  v->y = z * view.cosp - d * view.sinp;
}


static inline void gridPoint(int gx, int gy, float *x, float *d) {
  int i = gx + gy * (WORLD3D_MAX_SIZE + 1);
  if (grid[i].stamp != view.stamp) {
    float dx = gx - view.x, dy = gy - view.y;
    grid[i].stamp = view.stamp;
    grid[i].x = dy * view.cosa - dx * view.sina;
    grid[i].d = dx * view.cosa + dy * view.sina;
  }
  *x = grid[i].x;
  *d = grid[i].d;
}


static inline void setHeight(vert_t *v, float x, float d, float z) {
  z -= view.z;
  v->x = x;
  v->z = d * view.cosp + z * view.sinp;
  v->y = z * view.cosp - d * view.sinp;
}


static plane_t *getFloorPlane(float z) {
  union { float f; unsigned i; } key;
  plane_t *p;
  key.f = z;
  p = &floorPlanes[(key.i ^ (key.i >> 17) ^ (key.i >> 21)) & 15];
  if (p->stamp != view.stamp || p->key != z) {
    float h = z - view.z;
    float ox = (view.x - view.basex) * RENDER3D_TEXELS;
    float oy = (view.y - view.basey) * RENDER3D_TEXELS;
    if (fabsf(h) < 1e-4f) h = 1e-4f;
    p->stamp = view.stamp;
    p->key = z;
    setGradient(&p->i, 0, 0, 1 / h);
    setGradient(&p->u, RENDER3D_TEXELS, 0, ox / h);
    setGradient(&p->v, 0, RENDER3D_TEXELS, oy / h);
    p->mipScale = 0.3f / fabsf(h);
  }
  return p;
}


static plane_t *getSlopePlane(const float *h, int a, int b, int c, int cx, int cy) {
  /* Plane through three corners of a floor or ceiling */
  float hx, hy, d, k;
  float ox = (view.x - view.basex) * RENDER3D_TEXELS;
  float oy = (view.y - view.basey) * RENDER3D_TEXELS;
  /* Of the three corners, two pairs are each on one side of the cell */
  hx = cornerX[a] != cornerX[b] && cornerY[a] == cornerY[b]
       ? (h[b] - h[a]) * (cornerX[b] - cornerX[a])
       : (h[c] - h[b]) * (cornerX[c] - cornerX[b]);
  hy = cornerY[a] != cornerY[b] && cornerX[a] == cornerX[b]
       ? (h[b] - h[a]) * (cornerY[b] - cornerY[a])
       : (h[c] - h[b]) * (cornerY[c] - cornerY[b]);
  /* Height of the plane above the camera, relative to it */
  d = h[b] + hx * (view.x - cx - cornerX[b]) + hy * (view.y - cy - cornerY[b]) - view.z;
  if (fabsf(d) < 1e-4f) d = 1e-4f;
  k = 1 / d;
  setGradient(&tempPlane.i, -hx * k, -hy * k, k);
  tempPlane.u.o = ox * tempPlane.i.o; tempPlane.u.x = ox * tempPlane.i.x;
  tempPlane.u.y = ox * tempPlane.i.y;
  tempPlane.v.o = oy * tempPlane.i.o; tempPlane.v.x = oy * tempPlane.i.x;
  tempPlane.v.y = oy * tempPlane.i.y;
  {
    grad_t g;
    setGradient(&g, RENDER3D_TEXELS, 0, 0);
    tempPlane.u.o += g.o; tempPlane.u.x += g.x; tempPlane.u.y += g.y;
    setGradient(&g, 0, RENDER3D_TEXELS, 0);
    tempPlane.v.o += g.o; tempPlane.v.x += g.x; tempPlane.v.y += g.y;
  }
  tempPlane.mipScale = 0;
  tempPlane.key = d;                  /* Height above the camera */
  return &tempPlane;
}


static plane_t *getWallPlane(int edge, int pos) {
  /* Walls along the grid lines x = pos (edges 1 and 3) or y = pos. u grows
   * to the right as seen from the camera's side */
  plane_t *p = &wallPlanes[edge & 1][pos];
  if (p->stamp != view.stamp) {
    float sign = edge == 0 || edge == 1 ? RENDER3D_TEXELS : -RENDER3D_TEXELS;
    float d, o;
    p->stamp = view.stamp;
    if (edge & 1) {
      d = pos - view.x;
      if (fabsf(d) < 1e-4f) d = 1e-4f;
      o = (view.y - view.basey) * sign;
      setGradient(&p->i, 1 / d, 0, 0);
      setGradient(&p->u, o / d, sign, 0);
      setGradient(&p->v, -view.z * RENDER3D_TEXELS / d, 0, -RENDER3D_TEXELS);
    } else {
      d = pos - view.y;
      if (fabsf(d) < 1e-4f) d = 1e-4f;
      o = (view.x - view.basex) * sign;
      setGradient(&p->i, 0, 1 / d, 0);
      setGradient(&p->u, sign, o / d, 0);
      setGradient(&p->v, 0, -view.z * RENDER3D_TEXELS / d, -RENDER3D_TEXELS);
    }
    p->mipScale = 0;
  }
  return p;
}


/* The cell being drawn */
static struct {
  cell_t *c;
  int x, y;
  int window[4];
  float gx[4], gd[4];                 /* Its corners in view space */
  int lightFloor[4], lightCeil[4];
} cur;


static void setFloorLight(const int *l) {
  poly.light = l[0];
  poly.lightu = l[1] - l[0];
  poly.lightv = l[3] - l[0];
  poly.lightuv = l[2] - l[1] - l[3] + l[0];
  setEven();
  poly.u0 = (cur.x - view.basex) * (RENDER3D_TEXELS << 16);
  poly.v0 = (cur.y - view.basey) * (RENDER3D_TEXELS << 16);
}


static void drawSurface(const float *h, const int *light, int tex, int up) {
  /* Draws the cell's floor (up = 1) or ceiling (up = -1) */
  vert_t v[4];
  int i, k, skip = -1;
  int flat = h[0] == h[1] && h[0] == h[2] && h[0] == h[3];
  if (!tex) return;
  if (cur.c->type >= CELL_DIAGONAL) skip = cur.c->type - CELL_DIAGONAL;

  if (flat && (view.z - h[0]) * up <= 0) return;
  setTexture(tex, FILL_OPAQUE);
  setFloorLight(light);

  if (flat || skip >= 0 ||
      fabsf(h[0] + h[2] - h[1] - h[3]) < 0.004f) {
    /* A single plane */
    int first = skip >= 0 ? skip + 1 : 0, n = 0;
    for (i = 0; i < (skip >= 0 ? 3 : 4); i++) {
      k = (first + i) & 3;
      setHeight(&v[n++], cur.gx[k], cur.gd[k], h[k]);
    }
    if (flat) {
      poly.plane = getFloorPlane(h[0]);
      poly.flatRows = 1;
    } else {
      poly.plane = getSlopePlane(h, first & 3, (first + 1) & 3, (first + 2) & 3,
                                 cur.x, cur.y);
      /* Is the camera on the visible side? */
      if (poly.plane->key * up > 0) return;
      poly.flatRows = 0;
    }
    drawOpen(v, n, cur.window);
  } else {
    /* Two triangles, 0 1 2 and 0 2 3, the closer one first */
    int first = (view.x - cur.x) < (view.y - cur.y);
    for (i = 0; i < 2; i++) {
      int b = (i ^ first) ? 2 : 1;
      setHeight(&v[0], cur.gx[0], cur.gd[0], h[0]);
      setHeight(&v[1], cur.gx[b], cur.gd[b], h[b]);
      setHeight(&v[2], cur.gx[b + 1], cur.gd[b + 1], h[b + 1]);
      poly.plane = b == 1 ? getSlopePlane(h, 0, 1, 2, cur.x, cur.y)
                          : getSlopePlane(h, 2, 3, 0, cur.x, cur.y);
      if (poly.plane->key * up > 0) continue;
      poly.flatRows = 0;
      drawOpen(v, 3, cur.window);
    }
  }
}


static void setWallLight(int a, int b, int edge) {
  /* From the light at the floor and the ceiling of both corners */
  float bottom = (cur.c->floor[a] + cur.c->floor[b]) * 0.5f;
  float height = (cur.c->ceil[a] + cur.c->ceil[b]) * 0.5f - bottom;
  int dl = cur.lightCeil[a] - cur.lightFloor[a];
  int dr = cur.lightCeil[b] - cur.lightFloor[b];
  poly.light = cur.lightFloor[a];
  poly.lightu = cur.lightFloor[b] - cur.lightFloor[a];
  if (dl | dr) {
    float ih = height > 0.01f ? 1 / height : 0;
    /* v grows downwards */
    poly.lightv = -toInt(dl * ih);
    poly.lightuv = -toInt((dr - dl) * ih);
  } else {
    poly.lightv = poly.lightuv = 0;
  }
  setEven();
  poly.v0 = toInt(-bottom * (RENDER3D_TEXELS * 65536.0f));
  switch (edge) {
    case 0 : poly.u0 = cur.x - view.basex; break;
    case 1 : poly.u0 = cur.y - view.basey; break;
    case 2 : poly.u0 = view.basex - cur.x - 1; break;
    case 3 : poly.u0 = view.basey - cur.y - 1; break;
  }
  poly.u0 *= RENDER3D_TEXELS << 16;
}


static int wallPolygon(vert_t *v, int a, int b, float a0, float b0,
                       float a1, float b1) {
  /* The part of the wall between the corners a and b above a0/b0 and below
   * a1/b1. Returns the number of corners */
  float xa = cur.gx[a], da = cur.gd[a], xb = cur.gx[b], db = cur.gd[b];
  if (a1 <= a0 && b1 <= b0) return 0;
  if (a1 < a0 || b1 < b0) {
    /* The lines cross */
    float t = (a1 - a0) / ((a1 - a0) - (b1 - b0));
    float x = xa + (xb - xa) * t, d = da + (db - da) * t, z = a0 + (b0 - a0) * t;
    if (a1 < a0) { xa = x; da = d; a0 = a1 = z; }
    else { xb = x; db = d; b0 = b1 = z; }
  }
  setHeight(&v[0], xa, da, a1);
  setHeight(&v[1], xb, db, b1);
  setHeight(&v[2], xb, db, b0);
  setHeight(&v[3], xa, da, a0);
  return 4;
}


static void drawWall(int edge, int tex, float a0, float b0, float a1, float b1) {
  vert_t v[4];
  int a = edge, b = (edge + 1) & 3;
  if (!tex || !wallPolygon(v, a, b, a0, b0, a1, b1)) return;
  setTexture(tex, FILL_OPAQUE);
  setWallLight(a, b, edge);
  poly.plane = getWallPlane(edge, edge & 1 ? cur.x + cornerX[a] : cur.y + cornerY[a]);
  poly.flatRows = 0;
  drawOpen(v, 4, cur.window);
}


static void drawDiagonal(void) {
  /* The diagonal wall goes from the corner after the solid one to the corner
   * before it, or the other way round, as seen from the open half */
  cell_t *c = cur.c;
  int k = c->type - CELL_DIAGONAL, a = (k + 3) & 3, b = (k + 1) & 3;
  float o[3], s[3], t[3] = { 0, 0, -1.0f / RENDER3D_TEXELS };
  float side;
  vert_t v[4];
  /* Seen from the open half, the corner before the solid one is on the left */
  o[0] = cur.x + cornerX[a] - view.x;
  o[1] = cur.y + cornerY[a] - view.y;
  o[2] = -view.z;
  s[0] = (cornerX[b] - cornerX[a]) / (float) RENDER3D_TEXELS;
  s[1] = (cornerY[b] - cornerY[a]) / (float) RENDER3D_TEXELS;
  s[2] = 0;
  /* Is the camera on the open side? */
  side = o[0] * s[1] - o[1] * s[0];
  if (side <= 0) return;
  if (!c->diagTex) return;
  if (!wallPolygon(v, a, b, c->floor[a], c->floor[b], c->ceil[a], c->ceil[b])) return;
  setTexture(c->diagTex, FILL_OPAQUE);
  setWallLight(a, b, 0);
  poly.u0 = 0;
  setPlane(&tempPlane, o, s, t);
  poly.plane = &tempPlane;
  poly.flatRows = 0;
  drawOpen(v, 4, cur.window);
}


static void addItem(int kind, int id, int edge, const int *box) {
  item_t *it = &items[itemCount];
  if (itemCount >= MAX_ITEMS) return;
  it->saved = saveSpans(box[0], box[1], box[2], box[3]);
  if (it->saved < 0) return;
  it->kind = kind;
  it->id = id;
  it->edge = edge;
  it->cellx = cur.x;
  it->celly = cur.y;
  memcpy(it->box, box, sizeof(it->box));
  itemCount++;
}


static void addObjects(void) {
  /* Saves where the objects in this cell are visible, sorted by distance */
  static struct { short id; float d; } found[64];
  int count = 0, i, n;
  for (n = cur.c->firstNode; n >= 0; n = nodes[n].next) {
    object3d_t *o = &view.world->objects[nodes[n].object];
    float dx, dy, d;
    if (o->stamp == view.stamp || count >= 64) continue;
    o->stamp = view.stamp;
    dx = o->x - view.x; dy = o->y - view.y;
    d = dx * view.cosa + dy * view.sina;
    for (i = count++; i > 0 && found[i - 1].d > d; i--) found[i] = found[i - 1];
    found[i].id = nodes[n].object;
    found[i].d = d;
  }
  for (i = 0; i < count; i++) {
    /* Bounds on the screen */
    object3d_t *o = &view.world->objects[found[i].id];
    int box[4] = { 0, 0, view.width, view.height };
    vert_t v;
    float r, h, iz, x0, x1, y0, y1;
    if (o->kind == OBJECT_SPRITE) {
      r = o->w * 0.5f; h = o->h;
      toView(&v, o->x - view.x, o->y - view.y, o->z + h * 0.5f - view.z);
    } else {
      mesh3d_t *m = render3d_getMesh(o->asset);
      if (!m) continue;
      r = m->radius * o->w;
      h = (m->top - m->bottom) * o->w;
      toView(&v, o->x - view.x, o->y - view.y,
             o->z + (m->top + m->bottom) * 0.5f * o->w - view.z);
    }
    r = sqrt(r * r + h * h * 0.25f);
    if (v.z < -r) continue;
    if (v.z > r + 0.05f) {
      iz = 1 / (v.z - r);
      x0 = view.cx + (v.x - r) * view.fx * (v.x > r ? 1 / (v.z + r) : iz);
      x1 = view.cx + (v.x + r) * view.fx * (v.x < -r ? 1 / (v.z + r) : iz);
      y0 = view.cy - (v.y + r) * view.fy * (v.y < -r ? 1 / (v.z + r) : iz);
      y1 = view.cy - (v.y - r) * view.fy * (v.y > r ? 1 / (v.z + r) : iz);
      if (x0 >= view.width || x1 <= 0 || y0 >= view.height || y1 <= 0) continue;
      if (x0 > 0) box[0] = x0;
      if (y0 > 0) box[1] = y0;
      if (x1 < view.width - 1) box[2] = (int) x1 + 1;
      if (y1 < view.height - 1) box[3] = (int) y1 + 1;
    }
    addItem(ITEM_OBJECT, found[i].id, 0, box);
  }
}


/* Cells still to be visited */
static cell_t *queue[WORLD3D_MAX_SIZE * WORLD3D_MAX_SIZE];
static short queuePos[WORLD3D_MAX_SIZE * WORLD3D_MAX_SIZE][2];
static int queueHead, queueTail;


static void enqueue(int x, int y, const int *window) {
  cell_t *c = &view.world->cells[x + y * view.world->width];
  if (c->stamp != view.stamp) {
    c->stamp = view.stamp;
    c->wx0 = window[0]; c->wy0 = window[1];
    c->wx1 = window[2]; c->wy1 = window[3];
    queuePos[queueTail][0] = x;
    queuePos[queueTail][1] = y;
    queue[queueTail++] = c;
  } else {
    /* Also visible through another opening */
    if (window[0] < c->wx0) c->wx0 = window[0];
    if (window[1] < c->wy0) c->wy0 = window[1];
    if (window[2] > c->wx1) c->wx1 = window[2];
    if (window[3] > c->wy1) c->wy1 = window[3];
  }
}


static void loadLight(void) {
  /* Baked light plus the dynamic lights in reach */
  cell_t *c = cur.c;
  int k, i;
  for (k = 0; k < 4; k++) {
    cur.lightFloor[k] = c->lightFloor[k];
    cur.lightCeil[k] = c->lightCeil[k];
  }
  if (!c->dynamic) return;
  for (i = 0; i < WORLD3D_MAX_DYNAMIC; i++) {
    light3d_t *l = &view.world->dynamic[i];
    float ir, b;
    if (!(c->dynamic & (1 << i))) continue;
    ir = 1 / (l->radius * l->radius);
    b = l->brightness * (RENDER3D_NORMAL * 256);
    for (k = 0; k < 4; k++) {
      float dx = cur.x + cornerX[k] - l->x, dy = cur.y + cornerY[k] - l->y;
      float d2 = dx * dx + dy * dy, dz, d;
      dz = c->floor[k] - l->z;
      d = 1 - (d2 + dz * dz) * ir;
      if (d > 0) cur.lightFloor[k] += toInt(d * d * b);
      dz = c->ceil[k] - l->z;
      d = 1 - (d2 + dz * dz) * ir;
      if (d > 0) cur.lightCeil[k] += toInt(d * d * b);
    }
  }
}


static void visitCell(cell_t *c, int x, int y) {
  static const int edgeDx[4] = { 0, 1, 0, -1 }, edgeDy[4] = { -1, 0, 1, 0 };
  world3d_t *w = view.world;
  int e, k, facing[4];

  cur.c = c;
  cur.x = x;
  cur.y = y;
  cur.window[0] = c->wx0; cur.window[1] = c->wy0;
  cur.window[2] = c->wx1; cur.window[3] = c->wy1;
  if (!windowOpen(c->wx0, c->wy0, c->wx1, c->wy1)) return;

  w->statCells++;
  c->seen = 1;
  for (k = 0; k < 4; k++) {
    gridPoint(x + cornerX[k], y + cornerY[k], &cur.gx[k], &cur.gd[k]);
  }
  loadLight();

  /* Objects in this cell are in front of its walls */
  if (c->firstNode >= 0) addObjects();
  if (c->waterTex) {
    vert_t v[4];
    int box[4] = { c->wx0, c->wy0, c->wx1, c->wy1 };
    for (k = 0; k < 4; k++) setHeight(&v[k], cur.gx[k], cur.gd[k], c->water);
    if (projectPolygon(v, 4, NEAR, box)) addItem(ITEM_WATER, 0, 0, box);
  }

  drawSurface(c->floor, cur.lightFloor, c->floorTex, 1);
  drawSurface(c->ceil, cur.lightCeil, c->ceilTex, -1);
  if (c->type >= CELL_DIAGONAL) drawDiagonal();

  /* Edges on the far side, as seen from the camera */
  facing[0] = view.y > y;
  facing[1] = view.x < x + 1;
  facing[2] = view.y < y + 1;
  facing[3] = view.x > x;
  for (e = 0; e < 4; e++) {
    int a = e, b = (e + 1) & 3, na = (e + 3) & 3, nb = (e + 2) & 3, door;
    int nx = x + edgeDx[e], ny = y + edgeDy[e];
    float a0, b0, a1, b1;
    cell_t *n;
    vert_t v[4];
    int box[4];
    if (!facing[e] || !cell_edgeOpen(c, e)) continue;
    n = world3d_cell(w, nx, ny);
    if (!n || !cell_edgeOpen(n, (e + 2) & 3)) {
      drawWall(e, c->wallTex[e], c->floor[a], c->floor[b], c->ceil[a], c->ceil[b]);
      continue;
    }
    /* The parts of the wall below and above the opening */
    a0 = c->floor[a]; b0 = c->floor[b];
    a1 = c->ceil[a]; b1 = c->ceil[b];
    if (n->floor[na] > a0 || n->floor[nb] > b0) {
      float ta = n->floor[na], tb = n->floor[nb];
      if (ta > a1) ta = a1;
      if (tb > b1) tb = b1;
      drawWall(e, c->stepTex[e], a0, b0, ta, tb);
      if (ta > a0) a0 = ta;
      if (tb > b0) b0 = tb;
    }
    if (n->ceil[na] < a1 || n->ceil[nb] < b1) {
      float ta = n->ceil[na], tb = n->ceil[nb];
      if (ta < c->floor[a]) ta = c->floor[a];
      if (tb < c->floor[b]) tb = c->floor[b];
      drawWall(e, c->wallTex[e], ta, tb, a1, b1);
      if (ta < a1) a1 = ta;
      if (tb < b1) b1 = tb;
    }
    door = e == 0 ? c->door[0] : e == 3 ? c->door[1] :
           e == 1 ? n->door[1] : n->door[0];
    if (door) {
      door3d_t *d = &w->doors[door];
      float da = a0 + (a1 - a0) * d->open, db = b0 + (b1 - b0) * d->open;
      if (d->open < 1) {
        if (d->masked) {
          int count = wallPolygon(v, a, b, da, db, a1, b1);
          memcpy(box, cur.window, sizeof(box));
          if (count && projectPolygon(v, count, NEAR, box)) {
            addItem(ITEM_DOOR, door, e, box);
          }
        } else {
          /* The texture moves with the door */
          texture3d_t *t = render3d_getTexture(d->tex);
          int old = t ? t->offsetv : 0;
          if (t) t->offsetv = toInt((a0 + (a1 - a0) * d->open) * (RENDER3D_TEXELS * 65536.0f));
          drawWall(e, d->tex, da, db, a1, b1);
          if (t) t->offsetv = old;
          a1 = da;
          b1 = db;
        }
      }
    }
    if (wallPolygon(v, a, b, a0, b0, a1, b1)) {
      /* The next cell is visible through this opening. It can be extremely
       * close to the camera */
      memcpy(box, cur.window, sizeof(box));
      if (projectPolygon(v, 4, 1e-4f, box)) enqueue(nx, ny, box);
    }
  }
}


/*
 * Objects, water and see-through doors
 */

static int spriteTexture(const object3d_t *o, float dx, float dy);

static void drawSprite(object3d_t *o, const item_t *it) {
  texture3d_t *t;
  int tex = spriteTexture(o, view.x - o->x, view.y - o->y);
  float px[3], s[3], u[3] = { 0, 0, 0 }, rx = -view.sina, ry = view.cosa;
  vert_t v[4], top;
  float half = o->w * 0.5f;
  t = render3d_getTexture(tex);
  if (!t) return;
  t = &textures[t->frame];
  setTexture(tex, FILL_MASKED);
  px[0] = o->x - rx * half - view.x;
  px[1] = o->y - ry * half - view.y;
  px[2] = o->z + o->h - view.z;
  s[0] = rx * o->w / t->width;
  s[1] = ry * o->w / t->width;
  s[2] = 0;
  u[2] = -o->h / t->height;
  setPlane(&tempPlane, px, s, u);
  tempPlane.i.x = 0;
  poly.plane = &tempPlane;
  poly.flatRows = 1;
  /* Sprites have a different resolution than walls */
  tempPlane.mipScale = 0;
  poly.evenLight = 1;
  poly.light = o->bright ? RENDER3D_LIGHT_MAX * 2 :
               world3d_lightAt(view.world, o->x, o->y, o->z + o->h * 0.5f);
  toView(&top, px[0], px[1], px[2]);
  v[0] = v[1] = v[2] = v[3] = top;
  v[1].x += o->w;
  v[2].x += o->w;
  v[2].y -= o->h * view.cosp; v[2].z -= o->h * view.sinp;
  v[3].y -= o->h * view.cosp; v[3].z -= o->h * view.sinp;
  {
    float old[RENDER3D_MIPS], k = o->w * RENDER3D_TEXELS / t->width;
    int i;
    memcpy(old, view.mipz, sizeof(old));
    for (i = 0; i < RENDER3D_MIPS; i++) view.mipz[i] *= k;
    drawSaved(v, 4, it->box, it->saved);
    memcpy(view.mipz, old, sizeof(old));
  }
}


static void drawModel(object3d_t *o, const item_t *it) {
  mesh3d_t *m = render3d_getMesh(o->asset);
  float ca = cos(o->angle) * o->w, sa = sin(o->angle) * o->w;
  float ox = o->x - view.x, oy = o->y - view.y, oz = o->z - view.z;
  float iw = 1 / o->w;
  static vert_t verts[256];
  static struct { short face; float d; } order[128];
  int i, k, count = 0, light;
  if (!m) return;

  #define ROTATE(out, p)\
    out[0] = (p)[0] * ca - (p)[1] * sa;\
    out[1] = (p)[0] * sa + (p)[1] * ca;\
    out[2] = (p)[2] * o->w;

  for (i = 0; i < m->vertCount && i < 256; i++) {
    float p[3];
    ROTATE(p, m->verts + i * 3);
    toView(&verts[i], p[0] + ox, p[1] + oy, p[2] + oz);
  }
  /* Faces towards the camera, the farthest first */
  for (i = 0; i < m->faceCount && count < 128; i++) {
    face3d_t *f = &m->faces[i];
    float n[3], p[3], d = 0;
    ROTATE(n, f->normal);
    ROTATE(p, m->verts + f->index[0] * 3);
    if (n[0] * (p[0] + ox) + n[1] * (p[1] + oy) + n[2] * (p[2] + oz) >= 0) continue;
    for (k = 0; k < f->count; k++) d += verts[f->index[k]].z;
    d /= f->count;
    for (k = count++; k > 0 && order[k - 1].d < d; k--) order[k] = order[k - 1];
    order[k].face = i;
    order[k].d = d;
  }
  light = o->bright ? RENDER3D_LIGHT_MAX * 2 :
          world3d_lightAt(view.world, o->x, o->y,
                          o->z + (m->top + m->bottom) * 0.5f * o->w);
  for (i = 0; i < count; i++) {
    face3d_t *f = &m->faces[order[i].face];
    vert_t v[RENDER3D_MAX_VERTS];
    float p[3], s[3], t[3], n[3];
    ROTATE(p, f->origin);
    ROTATE(s, f->s);
    ROTATE(t, f->t);
    ROTATE(n, f->normal);
    p[0] += ox; p[1] += oy; p[2] += oz;
    setPlane(&tempPlane, p, s, t);
    for (k = 0; k < f->count; k++) v[k] = verts[f->index[k]];
    setTexture(f->tex, FILL_MASKED);
    poly.plane = &tempPlane;
    poly.flatRows = 0;
    poly.evenLight = 1;
    /* Shading: brightest from above and the north west */
    poly.light = o->bright ? light :
                 light * (0.8f + iw * (0.2f * n[2] - 0.12f * n[0] - 0.07f * n[1]));
    drawSaved(v, f->count, it->box, it->saved);
  }
  #undef ROTATE
}


static void drawItem(const item_t *it) {
  int k;
  vert_t v[4];
  if (it->kind == ITEM_OBJECT) {
    object3d_t *o = &view.world->objects[it->id];
    if (o->kind == OBJECT_SPRITE) drawSprite(o, it); else drawModel(o, it);
    return;
  }
  cur.c = world3d_cell(view.world, it->cellx, it->celly);
  cur.x = it->cellx;
  cur.y = it->celly;
  for (k = 0; k < 4; k++) {
    gridPoint(cur.x + cornerX[k], cur.y + cornerY[k], &cur.gx[k], &cur.gd[k]);
  }
  loadLight();
  if (it->kind == ITEM_WATER) {
    for (k = 0; k < 4; k++) setHeight(&v[k], cur.gx[k], cur.gd[k], cur.c->water);
    setTexture(cur.c->waterTex, FILL_BLEND);
    setFloorLight(cur.lightFloor);
    poly.plane = getFloorPlane(cur.c->water);
    poly.flatRows = 1;
    drawSaved(v, 4, it->box, it->saved);
  } else {
    door3d_t *d = &view.world->doors[it->id];
    int e = it->edge, a = e, b = (e + 1) & 3, na = (e + 3) & 3, nb = (e + 2) & 3;
    static const int edgeDx[4] = { 0, 1, 0, -1 }, edgeDy[4] = { -1, 0, 1, 0 };
    cell_t *c = cur.c, *n = world3d_cell(view.world, cur.x + edgeDx[e], cur.y + edgeDy[e]);
    float a0 = c->floor[a], b0 = c->floor[b], a1 = c->ceil[a], b1 = c->ceil[b];
    if (n->floor[na] > a0) a0 = n->floor[na];
    if (n->floor[nb] > b0) b0 = n->floor[nb];
    if (n->ceil[na] < a1) a1 = n->ceil[na];
    if (n->ceil[nb] < b1) b1 = n->ceil[nb];
    k = wallPolygon(v, a, b, a0 + (a1 - a0) * d->open, b0 + (b1 - b0) * d->open, a1, b1);
    if (!k) return;
    setTexture(d->tex, FILL_MASKED);
    poly.offsetv += toInt((a0 + (a1 - a0) * d->open) * (RENDER3D_TEXELS * 65536.0f));
    setWallLight(a, b, e);
    poly.plane = getWallPlane(e, e & 1 ? cur.x + cornerX[a] : cur.y + cornerY[a]);
    poly.flatRows = 0;
    drawSaved(v, k, it->box, it->saved);
  }
}


/*
 * Frame
 */

static void setCamera(world3d_t *w, int width, int height, int detail) {
  static int stamp;
  float a = w->yaw, p = w->pitch, f;
  int i;
  view.world = w;
  view.width = width;
  view.height = height;
  view.stamp = ++stamp;
  view.x = w->camx; view.y = w->camy; view.z = w->camz;
  /* Exactly on the line between two cells it isn't clear which one the
   * camera is in */
  if (fabsf(view.x - toInt(view.x)) < 1e-3f) view.x = toInt(view.x) + 1e-3f;
  if (fabsf(view.y - toInt(view.y)) < 1e-3f) view.y = toInt(view.y) + 1e-3f;
  view.basex = (int) view.x & ~3;
  view.basey = (int) view.y & ~3;
  view.sina = sin(a); view.cosa = cos(a);
  view.sinp = sin(p); view.cosp = cos(p);
  view.fwd[0] = view.cosa * view.cosp;
  view.fwd[1] = view.sina * view.cosp;
  view.fwd[2] = view.sinp;
  view.right[0] = -view.sina;
  view.right[1] = view.cosa;
  view.right[2] = 0;
  view.up[0] = -view.cosa * view.sinp;
  view.up[1] = -view.sina * view.sinp;
  view.up[2] = view.cosp;
  view.cx = width * 0.5f;
  view.cy = height * 0.5f;
  /* Pixels are 1.2 times as high as wide on a 4:3 screen */
  f = width * detail * 0.5f / tan(w->fov * 0.5f);
  view.fx = f / detail;
  view.fy = f / (1.2f * detail);
  view.fx16 = view.fx * 16;
  view.fy16 = view.fy * 16;
  view.cx16 = view.cx * 16;
  view.cy16 = view.cy * 16;
  view.ifx = 1 / view.fx;
  view.ify = 1 / view.fy;
  view.torch = w->torch * RENDER3D_NORMAL * 256;
  view.fog = w->fog * RENDER3D_NORMAL * 256;
  /* Distances from which the smaller textures are used: when a texel is
   * smaller than 1/1.5 pixels, and so on */
  for (i = 0; i < RENDER3D_MIPS; i++) {
    view.mipz[i] = 1.5f * (1 << i) * f / RENDER3D_TEXELS;
  }
}


static int isPassage(world3d_t *w, int x, int y, int edge) {
  /* Can something be in this cell and the next one at the same time? */
  static const int edgeDx[4] = { 0, 1, 0, -1 }, edgeDy[4] = { -1, 0, 1, 0 };
  cell_t *c = world3d_cell(w, x, y);
  cell_t *n = world3d_cell(w, x + edgeDx[edge], y + edgeDy[edge]);
  int door;
  if (!c || !n || !cell_edgeOpen(c, edge) || !cell_edgeOpen(n, (edge + 2) & 3)) {
    return 0;
  }
  door = world3d_getDoor(w, x, y, edge);
  return !door || w->doors[door].open > 0;
}


static int isConnected(world3d_t *w, int x0, int y0, int x1, int y1) {
  int ex = x1 > x0 ? 1 : 3, ey = y1 > y0 ? 2 : 0;
  if (abs(x1 - x0) > 1 || abs(y1 - y0) > 1) return 1;
  if (x0 == x1) return y0 == y1 || isPassage(w, x0, y0, ey);
  if (y0 == y1) return isPassage(w, x0, y0, ex);
  return (isPassage(w, x0, y0, ex) && isPassage(w, x1, y0, ey)) ||
         (isPassage(w, x0, y0, ey) && isPassage(w, x0, y1, ex));
}


static void linkObjects(world3d_t *w) {
  /* Adds the objects to the lists of all cells they are in */
  int i, x, y;
  for (i = 0; i < w->width * w->height; i++) w->cells[i].firstNode = -1;
  nodeCount = 0;
  for (i = 1; i < w->objectCount; i++) {
    object3d_t *o = &w->objects[i];
    float r = o->w * 0.5f;
    int cx = o->x, cy = o->y, x0, y0, x1, y1;
    cell_t *own = world3d_cell(w, cx, cy);
    if (o->kind == OBJECT_FREE || o->hidden || !own) continue;
    if (o->kind == OBJECT_MODEL) {
      mesh3d_t *m = render3d_getMesh(o->asset);
      if (!m) continue;
      r = m->radius * o->w;
    }
    x0 = o->x - r; y0 = o->y - r; x1 = o->x + r; y1 = o->y + r;
    for (y = y0; y <= y1; y++) {
      for (x = x0; x <= x1; x++) {
        cell_t *c = world3d_cell(w, x, y);
        if (!c || c->type == CELL_SOLID || nodeCount >= MAX_NODES) continue;
        /* Not through walls or floors */
        if (c != own && (c->floor[0] > o->z + 0.5f || c->ceil[0] < o->z ||
                         !isConnected(w, cx, cy, x, y))) continue;
        nodes[nodeCount].object = i;
        nodes[nodeCount].next = c->firstNode;
        c->firstNode = nodeCount++;
      }
    }
  }
}


void render3d_draw(world3d_t *w, image_t *canvas, int x, int y,
                   int width, int height) {
  static pixel_t *half;               /* Used for low detail */
  int i, row, s, detail = detailMode, window[4];
  cell_t *c;

  /* The view has to be within the canvas */
  if (x < 0) { width += x; x = 0; }
  if (y < 0) { height += y; y = 0; }
  if (width > canvas->width - x) width = canvas->width - x;
  if (height > canvas->height - y) height = canvas->height - y;
  if (width > MAX_COLS) width = MAX_COLS;
  if (height > MAX_ROWS) height = MAX_ROWS;
  if (width < 2 || height < 1 || textureCount < 2) return;

  if (!reciprocal[2]) {
    reciprocal[1] = reciprocal[2] = INT_MAX;
    for (i = 3; i <= MAX_COLS; i++) reciprocal[i] = 4294967296.0 / i;
  }
  updateColormap();
  initDither();

  if (detail == 2 && !half) {
    half = malloc(MAX_COLS / 2 * (MAX_ROWS / 2));
    if (!half) detail = 1;
  }
  if (detail == 2) {
    /* Half the resolution; the pixels are doubled below */
    width &= ~1;
    height &= ~1;
    if (!height) return;
    view.buf = half;
    view.pitch = MAX_COLS / 2;
  } else {
    view.buf = canvas->data + x + y * canvas->width;
    view.pitch = canvas->width;
  }
  setCamera(w, width / detail, height / detail, detail);

  initSpans();
  arenaUsed = itemCount = 0;
  queueHead = queueTail = 0;
  w->statCells = statPolys = statSpans = statPixels = 0;
  linkObjects(w);
  world3d_spreadDynamic(w);

  window[0] = window[1] = 0;
  window[2] = view.width;
  window[3] = view.height;
  c = world3d_cell(w, floor(view.x), floor(view.y));
  if (c && c->type != CELL_SOLID) enqueue(view.x, view.y, window);
  while (queueHead < queueTail && openRows > 0) {
    i = queueHead++;
    visitCell(queue[i], queuePos[i][0], queuePos[i][1]);
  }

  /* Whatever is still open has nothing to show, eg. missing textures */
  for (row = 0; row < view.height; row++) {
    for (s = rowSpans[row]; s >= 0; s = spans[s].next) {
      memset(view.buf + row * view.pitch + spans[s].x0, r3d_colormap[0],
             spans[s].x1 - spans[s].x0);
    }
  }
  for (i = itemCount - 1; i >= 0; i--) drawItem(&items[i]);
  w->statPolys = statPolys;
  w->statSpans = statSpans;
  w->statPixels = statPixels;

  if (detail == 2) {
    for (row = 0; row < view.height; row++) {
      const pixel_t *src = half + row * view.pitch;
      pixel_t *dst = canvas->data + x + (y + row * 2) * canvas->width;
      unsigned short *d = (unsigned short*) dst;
      for (i = view.width; i > 0; i--) {
        unsigned p = *src++;
        *d++ = p | (p << 8);
      }
      memcpy(dst + canvas->width, dst, width);
    }
  }
}


/*
 * Between the screen and the world
 */

static float focalLength(const world3d_t *w, int width) {
  return width * 0.5f / tan(w->fov * 0.5f);
}


void render3d_screenRay(world3d_t *w, float sx, float sy, int width,
                        int height, float *dir) {
  /* Direction of the ray through a pixel of a view of the given size */
  float f = focalLength(w, width);
  float a = (sx - width * 0.5f) / f, b = (height * 0.5f - sy) * 1.2f / f;
  float ca = cos(w->yaw), sa = sin(w->yaw);
  float cp = cos(w->pitch), sp = sin(w->pitch), len;
  dir[0] = ca * cp - sa * a - ca * sp * b;
  dir[1] = sa * cp + ca * a - sa * sp * b;
  dir[2] = sp + cp * b;
  len = sqrt(dir[0] * dir[0] + dir[1] * dir[1] + dir[2] * dir[2]);
  dir[0] /= len; dir[1] /= len; dir[2] /= len;
}


int render3d_project(world3d_t *w, int width, int height, float x, float y,
                     float z, float *out) {
  /* Returns 0 if the position is behind the camera */
  float f = focalLength(w, width);
  float ca = cos(w->yaw), sa = sin(w->yaw);
  float cp = cos(w->pitch), sp = sin(w->pitch), d, depth;
  x -= w->camx; y -= w->camy; z -= w->camz;
  d = x * ca + y * sa;
  depth = d * cp + z * sp;
  if (depth < NEAR) return 0;
  out[0] = width * 0.5f + (y * ca - x * sa) * f / depth;
  out[1] = height * 0.5f - (z * cp - d * sp) * f / (1.2f * depth);
  out[2] = depth;
  return 1;
}


static int spriteTexture(const object3d_t *o, float dx, float dy) {
  /* The texture showing the sprite from the direction dx, dy. Consecutive
   * textures start with the front and go clockwise as seen from above */
  int k;
  if (o->views <= 1) return o->asset;
  k = floor((atan2(dy, dx) - o->angle) * o->views / (2 * (float) M_PI) + 0.5f);
  k %= o->views;
  return o->asset + (k < 0 ? k + o->views : k);
}


int render3d_spriteHit(world3d_t *w, object3d_t *o, float u, float v,
                       float dirx, float diry) {
  /* Is the sprite's pixel at u, v (0 to 1) opaque? */
  texture3d_t *t = render3d_getTexture(spriteTexture(o, -dirx, -diry));
  int x, y;
  if (!t) return 0;
  t = &textures[t->frame];
  x = u * t->width;
  y = v * t->height;
  if (x < 0 || y < 0 || x >= t->width || y >= t->height) return 0;
  return t->mip[0][x + y * 256] != 0;
}
