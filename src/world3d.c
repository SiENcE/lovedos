/**
 * Copyright (c) 2017 rxi
 *
 * This library is free software; you can redistribute it and/or modify it
 * under the terms of the MIT license. See LICENSE for details.
 */

#include <stdlib.h>
#include <string.h>
#include <math.h>

#include "lib/dmt/dmt.h"
#include "world3d.h"
#include "render3d.h"

static const int edgeDx[4] = { 0, 1, 0, -1 };
static const int edgeDy[4] = { -1, 0, 1, 0 };


static inline int ifloor(float x) {
  int i = x;
  return i - (x < i);
}


int world3d_init(world3d_t *w, int width, int height) {
  int i, k;
  memset(w, 0, sizeof(*w));
  w->width = width;
  w->height = height;
  w->cells = dmt_calloc(width * height, sizeof(*w->cells));
  if (!w->cells) return 0;
  for (i = 0; i < width * height; i++) {
    cell_t *c = &w->cells[i];
    for (k = 0; k < 4; k++) {
      c->ceil[k] = 1;
      c->lightFloor[k] = c->lightCeil[k] = RENDER3D_NORMAL << 8;
    }
  }
  w->doorCount = 1;
  w->objectCount = 1;
  w->fov = 1.2f;
  return 1;
}


void world3d_deinit(world3d_t *w) {
  dmt_free(w->cells);
  if (w->doors) dmt_free(w->doors);
  if (w->objects) dmt_free(w->objects);
  if (w->lights) dmt_free(w->lights);
}


static unsigned short *doorSlot(world3d_t *w, int *x, int *y, int *edge) {
  /* An edge is shared by two cells: it belongs to the one it is the north or
   * west edge of */
  cell_t *c;
  if (*edge == 1) { (*x)++; *edge = 3; }
  if (*edge == 2) { (*y)++; *edge = 0; }
  c = world3d_cell(w, *x, *y);
  return c ? &c->door[*edge == 3] : NULL;
}


int world3d_getDoor(world3d_t *w, int x, int y, int edge) {
  unsigned short *slot = doorSlot(w, &x, &y, &edge);
  return slot ? *slot : 0;
}


int world3d_setDoor(world3d_t *w, int x, int y, int edge, int tex, int masked) {
  unsigned short *slot = doorSlot(w, &x, &y, &edge);
  door3d_t *d;
  if (!slot) return 0;
  if (!*slot) {
    d = dmt_realloc(w->doors, (w->doorCount + 1) * sizeof(*d));
    if (!d) return 0;
    w->doors = d;
    *slot = w->doorCount++;
    memset(&w->doors[*slot], 0, sizeof(*d));
  }
  d = &w->doors[*slot];
  d->tex = tex;
  d->masked = masked;
  d->x = x;
  d->y = y;
  d->edge = edge;
  return *slot;
}


float world3d_planeAt(const float *h, float fx, float fy) {
  /* Height at a position (0 to 1) within a cell. Surfaces which aren't flat
   * are split into two triangles along the diagonal from corner 0 to 2 */
  if (fx > fy) {
    return h[0] + (h[1] - h[0]) * fx + (h[2] - h[1]) * fy;
  }
  return h[0] + (h[2] - h[3]) * fx + (h[3] - h[0]) * fy;
}


static int inSolidHalf(const cell_t *c, float fx, float fy, float margin) {
  /* Is the position within `margin` of the solid half of a diagonal cell? */
  float d;
  switch (c->type - CELL_DIAGONAL) {
    case 0  : d = fx + fy - 1; break;
    case 1  : d = fy - fx; break;
    case 2  : d = 1 - fx - fy; break;
    case 3  : d = fx - fy; break;
    default : return c->type == CELL_SOLID;
  }
  return d * 0.7071f < margin;
}


/*
 * Ray casting, used for picking, line of sight and baking light
 */

static int hitObjects(world3d_t *w, const float *from, const float *dir,
                      float maxdist, int ignore, hit3d_t *hit) {
  int i, found = 0;
  for (i = 1; i < w->objectCount; i++) {
    object3d_t *o = &w->objects[i];
    float t;
    if (o->kind == OBJECT_FREE || o->hidden || i == ignore) continue;
    if (o->kind == OBJECT_SPRITE) {
      /* The sprite's plane faces against the ray's horizontal direction */
      float len = sqrt(dir[0] * dir[0] + dir[1] * dir[1]);
      float nx, ny, dn, u, z;
      if (len < 1e-4f) continue;
      nx = dir[0] / len; ny = dir[1] / len;
      dn = dir[0] * nx + dir[1] * ny;
      t = ((o->x - from[0]) * nx + (o->y - from[1]) * ny) / dn;
      if (t <= 0 || t >= maxdist) continue;
      u = -(from[0] + dir[0] * t - o->x) * ny + (from[1] + dir[1] * t - o->y) * nx;
      z = from[2] + dir[2] * t - o->z;
      if (fabs(u) > o->w / 2 || z < 0 || z > o->h) continue;
      if (!render3d_spriteHit(w, o, u / o->w + 0.5f, 1 - z / o->h, nx, ny)) {
        continue;
      }
    } else {
      /* Bounding box of the mesh */
      mesh3d_t *m = render3d_getMesh(o->asset);
      float t0 = 0, t1 = maxdist, lo[3], hi[3];
      int k;
      if (!m) continue;
      for (k = 0; k < 2; k++) {
        float c = k ? o->y : o->x;
        float r = k ? o->sy : o->sx;
        if (r <= 0) r = m->radius * o->w * 0.7f;
        lo[k] = c - r; hi[k] = c + r;
      }
      lo[2] = o->z + m->bottom * o->w;
      hi[2] = o->z + m->top * o->w;
      for (k = 0; k < 3; k++) {
        if (fabs(dir[k]) < 1e-6f) {
          if (from[k] < lo[k] || from[k] > hi[k]) break;
        } else {
          float a = (lo[k] - from[k]) / dir[k], b = (hi[k] - from[k]) / dir[k];
          if (a > b) { float tmp = a; a = b; b = tmp; }
          if (a > t0) t0 = a;
          if (b < t1) t1 = b;
        }
      }
      if (k < 3 || t0 > t1 || t0 <= 0) continue;
      t = t0;
    }
    maxdist = t;
    hit->kind = HIT_OBJECT;
    hit->id = i;
    hit->dist = t;
    found = 1;
  }
  return found;
}


int world3d_raycast(world3d_t *w, const float *from, const float *dir,
                    float maxdist, int objects, int ignore, hit3d_t *hit) {
  /* Follows a ray through the cells until it hits something or gets to
   * `maxdist` (in multiples of `dir`). Returns 0 if nothing was hit */
  int cx = ifloor(from[0]), cy = ifloor(from[1]);
  float t = 0;
  float tdx = dir[0] ? fabs(1 / dir[0]) : 1e30f;
  float tdy = dir[1] ? fabs(1 / dir[1]) : 1e30f;
  float tx = dir[0] > 0 ? (cx + 1 - from[0]) * tdx : (from[0] - cx) * tdx;
  float ty = dir[1] > 0 ? (cy + 1 - from[1]) * tdy : (from[1] - cy) * tdy;
  hit3d_t h;

  memset(&h, 0, sizeof(h));
  if (dir[0] == 0) tx = 1e30f;
  if (dir[1] == 0) ty = 1e30f;

  while (1) {
    cell_t *c = world3d_cell(w, cx, cy), *n;
    float t1 = tx < ty ? tx : ty;
    int edge = tx < ty ? (dir[0] > 0 ? 1 : 3) : (dir[1] > 0 ? 2 : 0);
    float x0, y0, z0, x1, y1, z1, f0, f1, c0, c1;
    int end = 0;

    h.cellx = cx; h.celly = cy; h.edge = edge;
    if (!c || c->type == CELL_SOLID) { h.kind = HIT_WALL; h.dist = t; break; }
    if (t1 > maxdist) { t1 = maxdist; end = 1; }

    /* Within the cell: compare the heights where the ray enters and leaves */
    x0 = from[0] + dir[0] * t - cx;  y0 = from[1] + dir[1] * t - cy;
    x1 = from[0] + dir[0] * t1 - cx; y1 = from[1] + dir[1] * t1 - cy;
    z0 = from[2] + dir[2] * t;       z1 = from[2] + dir[2] * t1;
    if (c->type >= CELL_DIAGONAL) {
      int s0 = inSolidHalf(c, x0, y0, 0), s1 = inSolidHalf(c, x1, y1, 0);
      if (s0 || s1) {
        /* Bisect to find where the ray meets the diagonal wall */
        float a = t, b = t1;
        int i;
        if (!s0) {
          for (i = 0; i < 12; i++) {
            float m = (a + b) / 2;
            if (inSolidHalf(c, from[0] + dir[0] * m - cx,
                            from[1] + dir[1] * m - cy, 0)) b = m; else a = m;
          }
        }
        t1 = s0 ? t : a;
        x1 = from[0] + dir[0] * t1 - cx;
        y1 = from[1] + dir[1] * t1 - cy;
        z1 = from[2] + dir[2] * t1;
        h.edge = 4;
        end = 2;
      }
    }
    f0 = world3d_planeAt(c->floor, x0, y0) - z0;
    f1 = world3d_planeAt(c->floor, x1, y1) - z1;
    c0 = z0 - world3d_planeAt(c->ceil, x0, y0);
    c1 = z1 - world3d_planeAt(c->ceil, x1, y1);
    if (f1 > 0) {
      h.kind = HIT_FLOOR;
      h.dist = f0 >= 0 ? t : t + (t1 - t) * (f0 / (f0 - f1));
      break;
    }
    if (c1 > 0) {
      h.kind = HIT_CEILING;
      h.dist = c0 >= 0 ? t : t + (t1 - t) * (c0 / (c0 - c1));
      break;
    }
    if (end == 1) break;
    h.dist = t1;
    if (end == 2) { h.kind = HIT_WALL; break; }

    /* Through the edge into the next cell */
    n = world3d_cell(w, cx + edgeDx[edge], cy + edgeDy[edge]);
    if (!cell_edgeOpen(c, edge) || !n || !cell_edgeOpen(n, (edge + 2) & 3)) {
      h.kind = HIT_WALL;
      break;
    }
    x1 -= edgeDx[edge];
    y1 -= edgeDy[edge];
    f1 = world3d_planeAt(n->floor, x1, y1);
    c1 = world3d_planeAt(n->ceil, x1, y1);
    if (z1 < f1 || z1 > c1) { h.kind = HIT_WALL; break; }
    h.id = world3d_getDoor(w, cx, cy, edge);
    if (h.id) {
      door3d_t *d = &w->doors[h.id];
      float bottom = world3d_planeAt(c->floor, x1 + edgeDx[edge], y1 + edgeDy[edge]);
      float top = world3d_planeAt(c->ceil, x1 + edgeDx[edge], y1 + edgeDy[edge]);
      if (f1 > bottom) bottom = f1;
      if (c1 < top) top = c1;
      /* Light passes a portcullis, but it can be clicked */
      if (z1 > bottom + (top - bottom) * d->open && (objects || !d->masked)) {
        h.kind = HIT_DOOR;
        break;
      }
      h.id = 0;
    }
    t = t1;
    cx += edgeDx[edge];
    cy += edgeDy[edge];
    if (tx < ty) tx += tdx; else ty += tdy;
  }

  if (h.kind == HIT_NONE) h.dist = maxdist;
  if (objects) hitObjects(w, from, dir, h.dist, ignore, &h);
  if (hit) {
    h.x = from[0] + dir[0] * h.dist;
    h.y = from[1] + dir[1] * h.dist;
    h.z = from[2] + dir[2] * h.dist;
    *hit = h;
  }
  return h.kind != HIT_NONE;
}


/*
 * Light
 */

static float fall(const light3d_t *l, float x, float y, float z) {
  /* Brightness of a light at a distance, smoothly reaching 0 at its radius */
  float dx = x - l->x, dy = y - l->y, dz = z - l->z;
  float d = (dx * dx + dy * dy + dz * dz) / (l->radius * l->radius);
  if (d >= 1) return 0;
  d = 1 - d;
  return l->brightness * d * d * (RENDER3D_NORMAL * 256);
}


static inline int clampLight(float v) {
  if (v < 0) return 0;
  if (v > RENDER3D_LIGHT_MAX) return RENDER3D_LIGHT_MAX;
  return v;
}


void world3d_bake(world3d_t *w, float ambient) {
  /* Calculates the light at the corners of all floors and ceilings, with
   * shadows. Every cell has its own corners so that light doesn't get through
   * walls; corners of cells which are open to each other are averaged */
  static const float corner[4][2] = { {0, 0}, {1, 0}, {1, 1}, {0, 1} };
  int x, y, k, i, pass;
  float *acc = calloc(w->width * w->height * 8, sizeof(float));
  if (!acc) return;

  for (y = 0; y < w->height; y++) {
    for (x = 0; x < w->width; x++) {
      cell_t *c = world3d_cell(w, x, y);
      float *a = acc + (x + y * w->width) * 8;
      if (c->type == CELL_SOLID) continue;
      for (k = 0; k < 8; k++) {
        /* The corner, moved slightly into the cell's open part */
        float px = x + 0.5f + (corner[k & 3][0] - 0.5f) * 0.94f;
        float py = y + 0.5f + (corner[k & 3][1] - 0.5f) * 0.94f;
        float pz, v = ambient * RENDER3D_NORMAL * 256;
        if (c->type >= CELL_DIAGONAL && (k & 3) == c->type - CELL_DIAGONAL) {
          px = x + 0.5f; py = y + 0.5f;
        }
        pz = k < 4 ? world3d_planeAt(c->floor, px - x, py - y) + 0.05f
                   : world3d_planeAt(c->ceil, px - x, py - y) - 0.05f;
        for (i = 0; i < w->lightCount; i++) {
          light3d_t *l = &w->lights[i];
          float from[3] = { l->x, l->y, l->z };
          float dir[3] = { px - l->x, py - l->y, pz - l->z };
          float b = fall(l, px, py, pz);
          if (b < 32) continue;
          if (world3d_raycast(w, from, dir, 0.999f, 0, 0, NULL)) continue;
          v += b;
        }
        a[k] = v;
      }
    }
  }

  for (pass = 0; pass < 2; pass++) {
    /* pass 0: floors, 1: ceilings. The four cells around a grid point are
     * joined through the edges between them which are open */
    float *base = acc + pass * 4;
    int gx, gy;
    for (gy = 0; gy <= w->height; gy++) {
      for (gx = 0; gx <= w->width; gx++) {
        /* Cells clockwise from the north west one, the corner they have at
         * this point and the edge towards the next one */
        static const int ox[4] = { -1, 0, 0, -1 }, oy[4] = { -1, -1, 0, 0 };
        static const int cornerOf[4] = { 2, 3, 0, 1 }, edgeTo[4] = { 1, 2, 3, 0 };
        cell_t *cs[4];
        int group[4], g;
        for (k = 0; k < 4; k++) {
          cs[k] = world3d_cell(w, gx + ox[k], gy + oy[k]);
          if (cs[k] && cs[k]->type == CELL_SOLID) cs[k] = NULL;
          group[k] = k;
        }
        for (k = 0; k < 4; k++) {
          int n = (k + 1) & 3, door;
          float h0, h1;
          if (!cs[k] || !cs[n]) continue;
          if (!cell_edgeOpen(cs[k], edgeTo[k])) continue;
          if (!cell_edgeOpen(cs[n], (edgeTo[k] + 2) & 3)) continue;
          door = world3d_getDoor(w, gx + ox[k], gy + oy[k], edgeTo[k]);
          if (door && !w->doors[door].masked) continue;
          h0 = pass ? cs[k]->ceil[cornerOf[k]] : cs[k]->floor[cornerOf[k]];
          h1 = pass ? cs[n]->ceil[cornerOf[n]] : cs[n]->floor[cornerOf[n]];
          if (fabs(h0 - h1) > 0.3f) continue;
          for (i = 0, g = group[n]; i < 4; i++) {
            if (group[i] == g) group[i] = group[k];
          }
        }
        for (g = 0; g < 4; g++) {
          float sum = 0;
          int n = 0, v;
          for (k = 0; k < 4; k++) {
            if (cs[k] && group[k] == g) {
              sum += base[((gx + ox[k]) + (gy + oy[k]) * w->width) * 8 + cornerOf[k]];
              n++;
            }
          }
          if (!n) continue;
          v = clampLight(sum / n);
          for (k = 0; k < 4; k++) {
            if (cs[k] && group[k] == g) {
              if (pass) cs[k]->lightCeil[cornerOf[k]] = v;
              else cs[k]->lightFloor[cornerOf[k]] = v;
            }
          }
        }
      }
    }
  }
  free(acc);
}


void world3d_spreadDynamic(world3d_t *w) {
  /* Marks the cells each dynamic light gets to: they are found by spreading
   * out from its cell through open edges, so that it doesn't shine through
   * walls. This is far cheaper than casting rays */
  static short queue[WORLD3D_MAX_SIZE * WORLD3D_MAX_SIZE][2];
  int i, e;
  for (i = 0; i < w->width * w->height; i++) w->cells[i].dynamic = 0;
  for (i = 0; i < WORLD3D_MAX_DYNAMIC; i++) {
    light3d_t *l = &w->dynamic[i];
    int head = 0, tail = 0, bit = 1 << i;
    int lx = ifloor(l->x), ly = ifloor(l->y);
    cell_t *c = world3d_cell(w, lx, ly);
    if (l->brightness <= 0 || !c || c->type == CELL_SOLID) continue;
    c->dynamic |= bit;
    queue[tail][0] = lx; queue[tail++][1] = ly;
    while (head < tail) {
      int x = queue[head][0], y = queue[head++][1];
      c = world3d_cell(w, x, y);
      for (e = 0; e < 4; e++) {
        int nx = x + edgeDx[e], ny = y + edgeDy[e], door;
        float dx, dy;
        cell_t *n = world3d_cell(w, nx, ny);
        /* Only away from the light, which keeps it from turning back */
        if (abs(nx - lx) + abs(ny - ly) < abs(x - lx) + abs(y - ly)) continue;
        if (!n || (n->dynamic & bit)) continue;
        if (!cell_edgeOpen(c, e) || !cell_edgeOpen(n, (e + 2) & 3)) continue;
        dx = nx + 0.5f - l->x; dy = ny + 0.5f - l->y;
        if (dx * dx + dy * dy > (l->radius + 0.71f) * (l->radius + 0.71f)) continue;
        door = world3d_getDoor(w, x, y, e);
        if (door && !w->doors[door].masked && w->doors[door].open < 0.1f) continue;
        n->dynamic |= bit;
        queue[tail][0] = nx; queue[tail++][1] = ny;
      }
    }
  }
}


int world3d_lightAt(world3d_t *w, float x, float y, float z) {
  /* Light at any position, in 8.8 fixed point */
  int cx = ifloor(x), cy = ifloor(y), i;
  cell_t *c = world3d_cell(w, cx, cy);
  float fx = x - cx, fy = y - cy, fz, f, t, bottom, top, v;
  if (!c || c->type == CELL_SOLID) return 0;
  #define BILERP(l) ((l[0] * (1 - fx) + l[1] * fx) * (1 - fy) +\
                     (l[3] * (1 - fx) + l[2] * fx) * fy)
  bottom = BILERP(c->lightFloor);
  top = BILERP(c->lightCeil);
  #undef BILERP
  f = world3d_planeAt(c->floor, fx, fy);
  t = world3d_planeAt(c->ceil, fx, fy);
  fz = t > f ? (z - f) / (t - f) : 0;
  if (fz < 0) fz = 0;
  if (fz > 1) fz = 1;
  v = bottom + (top - bottom) * fz;
  for (i = 0; i < WORLD3D_MAX_DYNAMIC; i++) {
    if (c->dynamic & (1 << i)) v += fall(&w->dynamic[i], x, y, z);
  }
  return clampLight(v);
}


/*
 * Movement
 */

typedef struct {
  float x, y, z, radius, height, step;
  int ignore;
  float floorz, ceilz;
} mover_t;


static int canStand(world3d_t *w, mover_t *m, float x, float y) {
  /* Checks all cells and solid objects touched by the mover at x, y and gets
   * the floor and ceiling there */
  int x0 = ifloor(x - m->radius), x1 = ifloor(x + m->radius);
  int y0 = ifloor(y - m->radius), y1 = ifloor(y + m->radius);
  int ccx = ifloor(x), ccy = ifloor(y);
  int cx, cy, i;
  float floorz = -1e30f, ceilz = 1e30f;

  for (cy = y0; cy <= y1; cy++) {
    for (cx = x0; cx <= x1; cx++) {
      cell_t *c = world3d_cell(w, cx, cy);
      /* The cell's point closest to the mover */
      float px = x < cx ? cx : x > cx + 1 ? cx + 1 : x;
      float py = y < cy ? cy : y > cy + 1 ? cy + 1 : y;
      float d = (px - x) * (px - x) + (py - y) * (py - y), h;
      if (d >= m->radius * m->radius) continue;
      if (!c || c->type == CELL_SOLID) return 0;
      if (c->type >= CELL_DIAGONAL) {
        if (inSolidHalf(c, x - cx, y - cy, m->radius)) {
          /* Only if the diagonal wall itself (not its extension beyond the
           * cell) is this close: use the point on it closest to the mover */
          int k = c->type - CELL_DIAGONAL;
          float ax = cx + (k == 1 || k == 2 ? 0 : 1) * 1.0f, ay = cy;
          float bx = cx + (k == 1 || k == 2 ? 1 : 0) * 1.0f, by = cy + 1, t;
          if (k == 0 || k == 2) { ax = cx + 1; bx = cx; }
          else { ax = cx; bx = cx + 1; }
          t = ((x - ax) * (bx - ax) + (y - ay) * (by - ay)) / 2;
          t = t < 0 ? 0 : t > 1 ? 1 : t;
          ax += (bx - ax) * t - x;
          ay += (by - ay) * t - y;
          if (ax * ax + ay * ay < m->radius * m->radius ||
              (ccx == cx && ccy == cy)) return 0;
        }
      }
      h = world3d_planeAt(c->floor, px - cx, py - cy);
      if (h > m->z + m->step) return 0;
      if (h > floorz) floorz = h;
      h = world3d_planeAt(c->ceil, px - cx, py - cy);
      if (h < ceilz) ceilz = h;
      /* Doors between the mover's own cell and this one */
      if (cx != ccx || cy != ccy) {
        int edge = cx > ccx ? 1 : cx < ccx ? 3 : cy > ccy ? 2 : 0;
        int door;
        if (cx != ccx && cy != ccy) continue;
        door = world3d_getDoor(w, ccx, ccy, edge);
        if (door) {
          float top = c->ceil[0], bottom = c->floor[0];
          top = bottom + (top - bottom) * w->doors[door].open;
          if (top < ceilz) ceilz = top;
        }
      }
    }
  }

  for (i = 1; i < w->objectCount; i++) {
    object3d_t *o = &w->objects[i];
    float dx, dy;
    if (o->kind == OBJECT_FREE || o->sz <= 0 || i == m->ignore) continue;
    dx = fabs(x - o->x) - o->sx;
    dy = fabs(y - o->y) - o->sy;
    if (dx < 0) dx = 0;
    if (dy < 0) dy = 0;
    if (dx * dx + dy * dy >= m->radius * m->radius) continue;
    if (o->z + o->sz <= m->z + m->step) {
      /* Walk on top of it */
      if (o->z + o->sz > floorz) floorz = o->z + o->sz;
    } else if (o->z >= m->z + m->height) {
      if (o->z < ceilz) ceilz = o->z;
    } else {
      return 0;
    }
  }

  if (ceilz - (floorz > m->z ? floorz : m->z) < m->height) return 0;
  m->floorz = floorz;
  m->ceilz = ceilz;
  return 1;
}


int world3d_move(world3d_t *w, float *x, float *y, float z, float dx, float dy,
                 float radius, float height, float step, int ignore,
                 float *floorz, float *ceilz) {
  /* Moves a cylinder, sliding along what it bumps into. Returns 1 if it
   * could move all the way */
  mover_t m = { *x, *y, z, radius, height, step, ignore, z, z + height };
  float len = sqrt(dx * dx + dy * dy);
  int n = 1 + (int) (len / (radius * 0.5f)), i, free = 1;
  dx /= n;
  dy /= n;
  canStand(w, &m, *x, *y);
  for (i = 0; i < n; i++) {
    float d;
    if (canStand(w, &m, *x + dx, *y + dy)) { *x += dx; *y += dy; continue; }
    free = 0;
    /* Along the walls, starting with the main direction */
    if (fabs(dx) > fabs(dy)) {
      if (dx && canStand(w, &m, *x + dx, *y)) { *x += dx; continue; }
      if (dy && canStand(w, &m, *x, *y + dy)) { *y += dy; continue; }
    } else {
      if (dy && canStand(w, &m, *x, *y + dy)) { *y += dy; continue; }
      if (dx && canStand(w, &m, *x + dx, *y)) { *x += dx; continue; }
    }
    /* Along diagonal walls */
    d = (dx + dy) / 2;
    if (d && canStand(w, &m, *x + d, *y + d)) { *x += d; *y += d; continue; }
    d = (dx - dy) / 2;
    if (d && canStand(w, &m, *x + d, *y - d)) { *x += d; *y -= d; continue; }
    break;
  }
  canStand(w, &m, *x, *y);
  *floorz = m.floorz;
  *ceilz = m.ceilz;
  return free;
}
