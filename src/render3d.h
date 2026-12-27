/**
 * Copyright (c) 2017 rxi
 *
 * This library is free software; you can redistribute it and/or modify it
 * under the terms of the MIT license. See LICENSE for details.
 */

#ifndef RENDER3D_H
#define RENDER3D_H

#include "image.h"
#include "world3d.h"

#define RENDER3D_LEVELS     32    /* Light levels */
#define RENDER3D_NORMAL     24    /* The level showing a texture's own colors */
#define RENDER3D_TEXELS     64    /* Texels per tile */
#define RENDER3D_MIPS       4
#define RENDER3D_MAX_VERTS  8     /* Corners of a mesh's face */

/* Brightest light in 8.8 fixed point; dithering adds up to 3/4 of a level */
#define RENDER3D_LIGHT_MAX  ((RENDER3D_LEVELS - 1) << 8)

typedef struct {
  pixel_t *mip[RENDER3D_MIPS];    /* Rows are 256 pixels apart */
  unsigned mask[RENDER3D_MIPS];   /* Wraps coordinates: (height-1)<<8 | (width-1) */
  int width, height;              /* Size of the image */
  int offsetu, offsetv;           /* 16.16 fixed point */
  int frame;                      /* Texture shown instead (for animations) */
  int glow;                       /* Has colors which aren't darkened */
} texture3d_t;

typedef struct {
  int count;                      /* Number of corners */
  unsigned short index[RENDER3D_MAX_VERTS];
  int tex;
  float normal[3], origin[3], s[3], t[3];
} face3d_t;

typedef struct {
  float *verts;
  int vertCount;
  face3d_t *faces;
  int faceCount;
  float radius, top, bottom;
} mesh3d_t;

void render3d_deinit(void);
int render3d_newTexture(const image_t *img, int id, const char **err);
int render3d_prepareBlend(int tex);
texture3d_t *render3d_getTexture(int id);
int render3d_newMesh(const mesh3d_t *mesh);
mesh3d_t *render3d_getMesh(int id);
void render3d_setShade(int r, int g, int b);
void render3d_setGlow(int color, int enable);
void render3d_setFilter(int enable);
void render3d_setDetail(int detail);
void render3d_draw(world3d_t *w, image_t *canvas, int x, int y,
                   int width, int height);
void render3d_screenRay(world3d_t *w, float sx, float sy, int width,
                        int height, float *dir);
int render3d_project(world3d_t *w, int width, int height, float x, float y,
                     float z, float *out);
int render3d_spriteHit(world3d_t *w, object3d_t *o, float u, float v,
                       float dirx, float diry);

#endif
