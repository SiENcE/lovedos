/**
 * Copyright (c) 2017 rxi
 *
 * This library is free software; you can redistribute it and/or modify it
 * under the terms of the MIT license. See LICENSE for details.
 */

#ifndef WORLD3D_H
#define WORLD3D_H

/* The map used by the 3D renderer: a grid of cells, each one tile (1x1 units)
 * in size with its own floor and ceiling. x and y are the map's axes (y points
 * south, as on the screen), z is the height.
 *
 * Corners and edges of a cell are numbered clockwise:
 *
 *    0 --N0-- 1
 *    |        |
 *   W3        E1
 *    |        |
 *    3 --S2-- 2
 */

#define WORLD3D_MAX_SIZE    64
#define WORLD3D_MAX_DYNAMIC 8

enum {
  CELL_SOLID,
  CELL_OPEN,
  CELL_DIAGONAL   /* + number of the corner which is solid */
};

typedef struct {
  float floor[4], ceil[4];          /* Heights at the corners */
  float water;                      /* Height of the water's surface */
  unsigned short floorTex, ceilTex, waterTex, diagTex;
  unsigned short wallTex[4];        /* Walls facing into this cell */
  unsigned short stepTex[4];        /* Walls below higher neighbours */
  unsigned short lightFloor[4], lightCeil[4];  /* Baked, 8.8 fixed point */
  unsigned short door[2];           /* Doors on the north and west edges */
  unsigned char type;
  unsigned char seen;               /* Has been visible (for automaps) */
  unsigned char dynamic;            /* Bit mask of dynamic lights in reach */
  /* Used while drawing a frame */
  int stamp;
  int firstNode;
  short wx0, wy0, wx1, wy1;         /* Part of the screen it's visible in */
} cell_t;

typedef struct {
  unsigned short tex;
  unsigned char masked;             /* See-through, eg. a portcullis */
  float open;                       /* 0 (closed) to 1; doors slide up */
  int x, y, edge;                   /* edge is 0 (north) or 3 (west) */
} door3d_t;

enum { OBJECT_FREE, OBJECT_SPRITE, OBJECT_MODEL };

typedef struct {
  unsigned char kind, hidden, bright, views;
  int asset;                        /* Texture or mesh */
  float x, y, z;                    /* Centre of the bottom */
  float w, h;                       /* Size of a sprite; w: scale of a model */
  float angle;
  float sx, sy, sz;                 /* Half size and height of its solid box */
  int stamp;
} object3d_t;

typedef struct {
  float x, y, z, radius, brightness;
} light3d_t;

typedef struct {
  int width, height;
  cell_t *cells;
  door3d_t *doors;                  /* Entry 0 is unused */
  int doorCount;
  object3d_t *objects;              /* Entry 0 is unused */
  int objectCount;
  light3d_t *lights;
  int lightCount;
  light3d_t dynamic[WORLD3D_MAX_DYNAMIC];
  /* Camera */
  float camx, camy, camz, yaw, pitch, fov;
  float torch;                      /* Brightness of the light carried */
  float fog;                        /* Loss of brightness per tile */
  /* Statistics of the last frame */
  int statCells, statPolys, statSpans, statPixels;
} world3d_t;

typedef struct {
  int kind;                         /* HIT_* */
  int id;                           /* Object or door */
  int cellx, celly, edge;
  float x, y, z, dist;
} hit3d_t;

enum { HIT_NONE, HIT_WALL, HIT_FLOOR, HIT_CEILING, HIT_DOOR, HIT_OBJECT };

static inline cell_t *world3d_cell(world3d_t *w, int x, int y) {
  if (x < 0 || y < 0 || x >= w->width || y >= w->height) return 0;
  return &w->cells[x + y * w->width];
}

static inline int cell_edgeOpen(const cell_t *c, int edge) {
  /* Is the cell not solid at this edge? */
  int k;
  if (c->type == CELL_SOLID) return 0;
  if (c->type == CELL_OPEN) return 1;
  k = c->type - CELL_DIAGONAL;
  return edge != k && edge != ((k + 3) & 3);
}

int world3d_init(world3d_t *w, int width, int height);
void world3d_deinit(world3d_t *w);
int world3d_getDoor(world3d_t *w, int x, int y, int edge);
int world3d_setDoor(world3d_t *w, int x, int y, int edge, int tex, int masked);
float world3d_planeAt(const float *h, float fx, float fy);
void world3d_bake(world3d_t *w, float ambient);
void world3d_spreadDynamic(world3d_t *w);
int world3d_lightAt(world3d_t *w, float x, float y, float z);
int world3d_raycast(world3d_t *w, const float *from, const float *dir,
                    float maxdist, int objects, int ignore, hit3d_t *hit);
int world3d_move(world3d_t *w, float *x, float *y, float z, float dx, float dy,
                 float radius, float height, float step, int ignore,
                 float *floorz, float *ceilz);

#endif
