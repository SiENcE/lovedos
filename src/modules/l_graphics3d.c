/**
 * Copyright (c) 2017 rxi
 *
 * This library is free software; you can redistribute it and/or modify it
 * under the terms of the MIT license. See LICENSE for details.
 */

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "lib/dmt/dmt.h"
#include "color.h"
#include "image.h"
#include "luaobj.h"
#include "render3d.h"
#include "world3d.h"

#define CLASS_TYPE  LUAOBJ_TYPE_WORLD3D
#define CLASS_NAME  "World3D"

extern image_t *graphics_canvas;

static const char *edgeNames[] = { "north", "east", "south", "west", NULL };


/*
 * Arguments
 */

static world3d_t *checkWorld(lua_State *L) {
  return luaobj_checkudata(L, 1, CLASS_TYPE);
}


static cell_t *checkCell(lua_State *L, world3d_t *w, int idx) {
  cell_t *c = world3d_cell(w, floor(luaL_checknumber(L, idx)),
                           floor(luaL_checknumber(L, idx + 1)));
  if (!c) luaL_argerror(L, idx, "outside of the world");
  return c;
}


static int checkEdge(lua_State *L, int idx) {
  return luaL_checkoption(L, idx, NULL, edgeNames);
}


static int checkTexture(lua_State *L, int idx) {
  /* 0 is allowed and means that nothing is drawn */
  int id = luaL_checkinteger(L, idx);
  if (id != 0 && !render3d_getTexture(id)) luaL_argerror(L, idx, "bad texture");
  return id;
}


static object3d_t *checkObject(lua_State *L, world3d_t *w, int idx) {
  int id = luaL_checkinteger(L, idx);
  if (id < 1 || id >= w->objectCount || w->objects[id].kind == OBJECT_FREE) {
    luaL_argerror(L, idx, "bad object");
  }
  return &w->objects[id];
}


static door3d_t *checkDoor(lua_State *L, world3d_t *w, int idx) {
  int id = luaL_checkinteger(L, idx);
  if (id < 1 || id >= w->doorCount) luaL_argerror(L, idx, "bad door");
  return &w->doors[id];
}


/*
 * Cells
 */

int l_world3d_getDimensions(lua_State *L) {
  world3d_t *w = checkWorld(L);
  lua_pushinteger(L, w->width);
  lua_pushinteger(L, w->height);
  return 2;
}


static const char *cellTypes[] = { "solid", "open", "nw", "ne", "se", "sw", NULL };

int l_world3d_setCell(lua_State *L) {
  /* setCell(x, y, type [, floor, ceiling]) */
  world3d_t *w = checkWorld(L);
  cell_t *c = checkCell(L, w, 2);
  int i;
  float f = luaL_optnumber(L, 5, 0), h = luaL_optnumber(L, 6, f + 1);
  c->type = luaL_checkoption(L, 4, NULL, cellTypes);
  if (!lua_isnoneornil(L, 5)) {
    for (i = 0; i < 4; i++) { c->floor[i] = f; c->ceil[i] = h; }
  }
  return 0;
}


int l_world3d_getCell(lua_State *L) {
  world3d_t *w = checkWorld(L);
  cell_t *c = world3d_cell(w, floor(luaL_checknumber(L, 2)),
                           floor(luaL_checknumber(L, 3)));
  lua_pushstring(L, cellTypes[c ? c->type : CELL_SOLID]);
  return 1;
}


static int setHeights(lua_State *L, float *h) {
  int i;
  h[0] = luaL_checknumber(L, 4);
  for (i = 1; i < 4; i++) h[i] = luaL_optnumber(L, 4 + i, h[0]);
  return 0;
}

int l_world3d_setFloor(lua_State *L) {
  /* setFloor(x, y, height) or a height for each corner: nw, ne, se, sw */
  return setHeights(L, checkCell(L, checkWorld(L), 2)->floor);
}

int l_world3d_setCeiling(lua_State *L) {
  return setHeights(L, checkCell(L, checkWorld(L), 2)->ceil);
}


static int getHeight(lua_State *L, int ceiling) {
  world3d_t *w = checkWorld(L);
  float x = luaL_checknumber(L, 2), y = luaL_checknumber(L, 3);
  cell_t *c = world3d_cell(w, floor(x), floor(y));
  if (!c || c->type == CELL_SOLID) return 0;
  lua_pushnumber(L, world3d_planeAt(ceiling ? c->ceil : c->floor,
                                    x - floor(x), y - floor(y)));
  return 1;
}

int l_world3d_getFloor(lua_State *L) { return getHeight(L, 0); }
int l_world3d_getCeiling(lua_State *L) { return getHeight(L, 1); }


int l_world3d_setTextures(lua_State *L) {
  /* setTextures(x, y, floor, ceiling, wall [, step]) */
  world3d_t *w = checkWorld(L);
  cell_t *c = checkCell(L, w, 2);
  int i;
  c->floorTex = checkTexture(L, 4);
  c->ceilTex = checkTexture(L, 5);
  c->diagTex = checkTexture(L, 6);
  for (i = 0; i < 4; i++) {
    c->wallTex[i] = c->diagTex;
    c->stepTex[i] = lua_isnoneornil(L, 7) ? c->diagTex : checkTexture(L, 7);
  }
  return 0;
}


int l_world3d_setWall(lua_State *L) {
  /* setWall(x, y, edge, texture [, step]); the edge "diagonal" is the wall
   * across a cell with a solid corner */
  world3d_t *w = checkWorld(L);
  cell_t *c = checkCell(L, w, 2);
  int edge, tex = checkTexture(L, 5);
  if (!strcmp(luaL_checkstring(L, 4), "diagonal")) {
    c->diagTex = tex;
    return 0;
  }
  edge = checkEdge(L, 4);
  c->wallTex[edge] = tex;
  if (!lua_isnoneornil(L, 6)) c->stepTex[edge] = checkTexture(L, 6);
  return 0;
}


int l_world3d_setWater(lua_State *L) {
  /* setWater(x, y, height, texture) or setWater(x, y) to remove it */
  world3d_t *w = checkWorld(L);
  cell_t *c = checkCell(L, w, 2);
  c->waterTex = 0;
  if (lua_isnoneornil(L, 4)) return 0;
  c->water = luaL_checknumber(L, 4);
  c->waterTex = checkTexture(L, 5);
  return 0;
}


int l_world3d_getWater(lua_State *L) {
  world3d_t *w = checkWorld(L);
  cell_t *c = world3d_cell(w, floor(luaL_checknumber(L, 2)),
                           floor(luaL_checknumber(L, 3)));
  if (!c || !c->waterTex) return 0;
  lua_pushnumber(L, c->water);
  return 1;
}


int l_world3d_isSeen(lua_State *L) {
  world3d_t *w = checkWorld(L);
  cell_t *c = world3d_cell(w, floor(luaL_checknumber(L, 2)),
                           floor(luaL_checknumber(L, 3)));
  lua_pushboolean(L, c && c->seen);
  return 1;
}


int l_world3d_setSeen(lua_State *L) {
  world3d_t *w = checkWorld(L);
  checkCell(L, w, 2)->seen = lua_toboolean(L, 4);
  return 0;
}


/*
 * Doors
 */

int l_world3d_setDoor(lua_State *L) {
  /* setDoor(x, y, edge, texture [, masked]) returns the door's id */
  world3d_t *w = checkWorld(L);
  int id;
  checkCell(L, w, 2);
  id = world3d_setDoor(w, floor(lua_tonumber(L, 2)), floor(lua_tonumber(L, 3)),
                       checkEdge(L, 4), checkTexture(L, 5), lua_toboolean(L, 6));
  if (!id) luaL_error(L, "could not add door");
  lua_pushinteger(L, id);
  return 1;
}


int l_world3d_setDoorOpen(lua_State *L) {
  door3d_t *d = checkDoor(L, checkWorld(L), 2);
  float open = luaL_checknumber(L, 3);
  d->open = open < 0 ? 0 : open > 1 ? 1 : open;
  return 0;
}


int l_world3d_getDoorOpen(lua_State *L) {
  lua_pushnumber(L, checkDoor(L, checkWorld(L), 2)->open);
  return 1;
}


/*
 * Light
 */

int l_world3d_addLight(lua_State *L) {
  /* addLight(x, y, z, radius [, brightness]) */
  world3d_t *w = checkWorld(L);
  light3d_t l, *p;
  l.x = luaL_checknumber(L, 2);
  l.y = luaL_checknumber(L, 3);
  l.z = luaL_checknumber(L, 4);
  l.radius = luaL_checknumber(L, 5);
  l.brightness = luaL_optnumber(L, 6, 1);
  if (l.radius <= 0) luaL_argerror(L, 5, "radius must be larger than 0");
  p = dmt_realloc(w->lights, (w->lightCount + 1) * sizeof(*p));
  if (!p) luaL_error(L, "out of memory");
  w->lights = p;
  p[w->lightCount++] = l;
  return 0;
}


int l_world3d_clearLights(lua_State *L) {
  checkWorld(L)->lightCount = 0;
  return 0;
}


int l_world3d_bakeLights(lua_State *L) {
  world3d_t *w = checkWorld(L);
  world3d_bake(w, luaL_optnumber(L, 2, 0));
  return 0;
}


int l_world3d_setDynamicLight(lua_State *L) {
  /* setDynamicLight(index, x, y, z, radius [, brightness]) or
   * setDynamicLight(index) to turn it off */
  world3d_t *w = checkWorld(L);
  int i = luaL_checkinteger(L, 2) - 1;
  light3d_t *l;
  if (i < 0 || i >= WORLD3D_MAX_DYNAMIC) luaL_argerror(L, 2, "bad index");
  l = &w->dynamic[i];
  l->brightness = 0;
  if (lua_isnoneornil(L, 3)) return 0;
  l->x = luaL_checknumber(L, 3);
  l->y = luaL_checknumber(L, 4);
  l->z = luaL_checknumber(L, 5);
  l->radius = luaL_checknumber(L, 6);
  if (l->radius <= 0) luaL_argerror(L, 6, "radius must be larger than 0");
  l->brightness = luaL_optnumber(L, 7, 1);
  return 0;
}


int l_world3d_setTorch(lua_State *L) {
  checkWorld(L)->torch = luaL_checknumber(L, 2);
  return 0;
}


int l_world3d_setFog(lua_State *L) {
  checkWorld(L)->fog = luaL_checknumber(L, 2);
  return 0;
}


int l_world3d_getLight(lua_State *L) {
  /* getLight(x, y, z): 1 is the brightness of the textures */
  world3d_t *w = checkWorld(L);
  int l = world3d_lightAt(w, luaL_checknumber(L, 2), luaL_checknumber(L, 3),
                          luaL_checknumber(L, 4));
  lua_pushnumber(L, l / (RENDER3D_NORMAL * 256.0));
  return 1;
}


/*
 * Objects
 */

static object3d_t *newObject(lua_State *L, world3d_t *w, int kind) {
  /* Pushes the id of the new object */
  object3d_t *o;
  int id;
  for (id = 1; id < w->objectCount; id++) {
    if (w->objects[id].kind == OBJECT_FREE) break;
  }
  if (id == w->objectCount) {
    o = dmt_realloc(w->objects, (id + 1) * sizeof(*o));
    if (!o) luaL_error(L, "out of memory");
    w->objects = o;
    w->objectCount++;
  }
  o = &w->objects[id];
  memset(o, 0, sizeof(*o));
  o->kind = kind;
  o->views = 1;
  lua_pushinteger(L, id);
  return o;
}


int l_world3d_newSprite(lua_State *L) {
  /* newSprite(texture, x, y, z, width, height [, views]) */
  world3d_t *w = checkWorld(L);
  int tex = checkTexture(L, 2), views = luaL_optinteger(L, 8, 1);
  float x = luaL_checknumber(L, 3), y = luaL_checknumber(L, 4);
  float z = luaL_checknumber(L, 5);
  float width = luaL_checknumber(L, 6), height = luaL_checknumber(L, 7);
  object3d_t *o;
  if (width <= 0) luaL_argerror(L, 6, "width must be larger than 0");
  if (height <= 0) luaL_argerror(L, 7, "height must be larger than 0");
  if (views < 1 || views > 64) luaL_argerror(L, 8, "bad number of views");
  o = newObject(L, w, OBJECT_SPRITE);
  o->asset = tex;
  o->x = x; o->y = y; o->z = z;
  o->w = width; o->h = height;
  o->views = views;
  return 1;
}


int l_world3d_newModel(lua_State *L) {
  /* newModel(mesh, x, y, z [, angle, scale]) */
  world3d_t *w = checkWorld(L);
  int mesh = luaL_checkinteger(L, 2);
  float x = luaL_checknumber(L, 3), y = luaL_checknumber(L, 4);
  float z = luaL_checknumber(L, 5);
  float angle = luaL_optnumber(L, 6, 0), scale = luaL_optnumber(L, 7, 1);
  object3d_t *o;
  if (!render3d_getMesh(mesh)) luaL_argerror(L, 2, "bad mesh");
  if (scale <= 0) luaL_argerror(L, 7, "scale must be larger than 0");
  o = newObject(L, w, OBJECT_MODEL);
  o->asset = mesh;
  o->x = x; o->y = y; o->z = z;
  o->angle = angle;
  o->w = scale;
  return 1;
}


int l_world3d_removeObject(lua_State *L) {
  checkObject(L, checkWorld(L), 2)->kind = OBJECT_FREE;
  return 0;
}


int l_world3d_setPosition(lua_State *L) {
  object3d_t *o = checkObject(L, checkWorld(L), 2);
  o->x = luaL_checknumber(L, 3);
  o->y = luaL_checknumber(L, 4);
  o->z = luaL_optnumber(L, 5, o->z);
  return 0;
}


int l_world3d_getPosition(lua_State *L) {
  object3d_t *o = checkObject(L, checkWorld(L), 2);
  lua_pushnumber(L, o->x);
  lua_pushnumber(L, o->y);
  lua_pushnumber(L, o->z);
  return 3;
}


int l_world3d_setAngle(lua_State *L) {
  object3d_t *o = checkObject(L, checkWorld(L), 2);
  o->angle = luaL_checknumber(L, 3);
  return 0;
}


int l_world3d_setSize(lua_State *L) {
  /* Width and height of a sprite, or the scale of a model */
  object3d_t *o = checkObject(L, checkWorld(L), 2);
  float width = luaL_checknumber(L, 3), height = luaL_optnumber(L, 4, width);
  if (width <= 0) luaL_argerror(L, 3, "must be larger than 0");
  if (height <= 0) luaL_argerror(L, 4, "must be larger than 0");
  o->w = width;
  o->h = height;
  return 0;
}


int l_world3d_setObjectTexture(lua_State *L) {
  object3d_t *o = checkObject(L, checkWorld(L), 2);
  int tex = checkTexture(L, 3);
  if (o->kind != OBJECT_SPRITE) luaL_argerror(L, 2, "not a sprite");
  o->asset = tex;
  return 0;
}


int l_world3d_setVisible(lua_State *L) {
  checkObject(L, checkWorld(L), 2)->hidden = !lua_toboolean(L, 3);
  return 0;
}


int l_world3d_setBright(lua_State *L) {
  checkObject(L, checkWorld(L), 2)->bright = lua_toboolean(L, 3);
  return 0;
}


int l_world3d_setSolid(lua_State *L) {
  /* setSolid(id, width, depth, height) or setSolid(id) */
  object3d_t *o = checkObject(L, checkWorld(L), 2);
  o->sx = luaL_optnumber(L, 3, 0) / 2;
  o->sy = luaL_optnumber(L, 4, 0) / 2;
  o->sz = luaL_optnumber(L, 5, 0);
  return 0;
}


/*
 * Movement and picking
 */

int l_world3d_move(lua_State *L) {
  /* move(x, y, z, dx, dy, radius, height [, step, ignore]) returns
   * x, y, floor, ceiling, moved */
  world3d_t *w = checkWorld(L);
  float x = luaL_checknumber(L, 2), y = luaL_checknumber(L, 3);
  float z = luaL_checknumber(L, 4);
  float dx = luaL_checknumber(L, 5), dy = luaL_checknumber(L, 6);
  float radius = luaL_checknumber(L, 7), height = luaL_checknumber(L, 8);
  float step = luaL_optnumber(L, 9, 0), floorz, ceilz;
  int free;
  if (radius <= 0) luaL_argerror(L, 7, "radius must be larger than 0");
  free = world3d_move(w, &x, &y, z, dx, dy, radius, height, step,
                      luaL_optinteger(L, 10, 0), &floorz, &ceilz);
  lua_pushnumber(L, x);
  lua_pushnumber(L, y);
  lua_pushnumber(L, floorz);
  lua_pushnumber(L, ceilz);
  lua_pushboolean(L, free);
  return 5;
}


static int pushHit(lua_State *L, int found, const hit3d_t *h) {
  /* kind, distance, x, y, z, id (objects and doors), cellx, celly, edge */
  static const char *kinds[] = {
    "none", "wall", "floor", "ceiling", "door", "object"
  };
  if (!found) return 0;
  lua_pushstring(L, kinds[h->kind]);
  lua_pushnumber(L, h->dist);
  lua_pushnumber(L, h->x);
  lua_pushnumber(L, h->y);
  lua_pushnumber(L, h->z);
  if (h->kind == HIT_OBJECT || h->kind == HIT_DOOR) lua_pushinteger(L, h->id);
  else lua_pushnil(L);
  lua_pushinteger(L, h->cellx);
  lua_pushinteger(L, h->celly);
  if (h->kind != HIT_WALL && h->kind != HIT_DOOR) lua_pushnil(L);
  else lua_pushstring(L, h->edge < 4 ? edgeNames[h->edge] : "diagonal");
  return 9;
}


int l_world3d_raycast(lua_State *L) {
  /* raycast(x, y, z, dx, dy, dz, distance [, objects, ignore]) */
  world3d_t *w = checkWorld(L);
  float from[3], dir[3], len;
  hit3d_t hit;
  int i, found;
  for (i = 0; i < 3; i++) {
    from[i] = luaL_checknumber(L, 2 + i);
    dir[i] = luaL_checknumber(L, 5 + i);
  }
  len = sqrt(dir[0] * dir[0] + dir[1] * dir[1] + dir[2] * dir[2]);
  if (len <= 0) luaL_argerror(L, 5, "bad direction");
  for (i = 0; i < 3; i++) dir[i] /= len;
  found = world3d_raycast(w, from, dir, luaL_checknumber(L, 8),
                          lua_toboolean(L, 9), luaL_optinteger(L, 10, 0), &hit);
  return pushHit(L, found, &hit);
}


int l_world3d_pick(lua_State *L) {
  /* pick(x, y, width, height [, distance]): what is at the position in a view
   * of the given size */
  world3d_t *w = checkWorld(L);
  float from[3] = { w->camx, w->camy, w->camz }, dir[3];
  hit3d_t hit;
  int found;
  render3d_screenRay(w, luaL_checknumber(L, 2), luaL_checknumber(L, 3),
                     luaL_checknumber(L, 4), luaL_checknumber(L, 5), dir);
  found = world3d_raycast(w, from, dir, luaL_optnumber(L, 6, 100), 1, 0, &hit);
  return pushHit(L, found, &hit);
}


int l_world3d_project(lua_State *L) {
  /* project(x, y, z, width, height) returns x, y, depth or nothing */
  world3d_t *w = checkWorld(L);
  float out[3];
  int i;
  if (!render3d_project(w, luaL_checknumber(L, 5), luaL_checknumber(L, 6),
                        luaL_checknumber(L, 2), luaL_checknumber(L, 3),
                        luaL_checknumber(L, 4), out)) return 0;
  for (i = 0; i < 3; i++) lua_pushnumber(L, out[i]);
  return 3;
}


/*
 * Drawing
 */

int l_world3d_setCamera(lua_State *L) {
  /* setCamera(x, y, z, yaw [, pitch, fov]) */
  world3d_t *w = checkWorld(L);
  float pitch = luaL_optnumber(L, 6, 0), fov = luaL_optnumber(L, 7, w->fov);
  if (fov < 0.1f || fov > 2.8f) luaL_argerror(L, 7, "bad field of view");
  w->camx = luaL_checknumber(L, 2);
  w->camy = luaL_checknumber(L, 3);
  w->camz = luaL_checknumber(L, 4);
  w->yaw = luaL_checknumber(L, 5);
  w->pitch = pitch < -1.5f ? -1.5f : pitch > 1.5f ? 1.5f : pitch;
  w->fov = fov;
  return 0;
}


int l_world3d_draw(lua_State *L) {
  /* draw([x, y, width, height]) on the current canvas */
  world3d_t *w = checkWorld(L);
  render3d_draw(w, graphics_canvas,
                floor(luaL_optnumber(L, 2, 0)), floor(luaL_optnumber(L, 3, 0)),
                luaL_optnumber(L, 4, graphics_canvas->width),
                luaL_optnumber(L, 5, graphics_canvas->height));
  return 0;
}


int l_world3d_getStats(lua_State *L) {
  world3d_t *w = checkWorld(L);
  lua_pushinteger(L, w->statCells);
  lua_pushinteger(L, w->statPolys);
  lua_pushinteger(L, w->statSpans);
  lua_pushinteger(L, w->statPixels);
  return 4;
}


int l_world3d_gc(lua_State *L) {
  world3d_deinit(checkWorld(L));
  return 0;
}


/*
 * love.graphics3d
 */

int l_graphics3d_newWorld(lua_State *L) {
  int width = luaL_checkinteger(L, 1), height = luaL_checkinteger(L, 2);
  world3d_t *self;
  if (width < 1 || width > WORLD3D_MAX_SIZE) luaL_argerror(L, 1, "bad size");
  if (height < 1 || height > WORLD3D_MAX_SIZE) luaL_argerror(L, 2, "bad size");
  self = luaobj_newudata(L, sizeof(*self));
  if (!world3d_init(self, width, height)) luaL_error(L, "out of memory");
  luaobj_setclass(L, CLASS_TYPE, CLASS_NAME);
  return 1;
}


int l_graphics3d_newTexture(lua_State *L) {
  /* newTexture(image [, id]) returns the texture's id. With an id, this
   * texture gets a new picture */
  const char *err = NULL;
  image_t *img = luaobj_checkudata(L, 1, LUAOBJ_TYPE_IMAGE);
  int id = 0;
  if (!lua_isnoneornil(L, 2)) {
    id = luaL_checkinteger(L, 2);
    if (!render3d_getTexture(id)) luaL_argerror(L, 2, "bad texture");
  }
  id = render3d_newTexture(img, id, &err);
  if (!id) luaL_error(L, "%s", err);
  lua_pushinteger(L, id);
  return 1;
}


int l_graphics3d_setTextureFrame(lua_State *L) {
  /* setTextureFrame(texture, other): shows another texture instead */
  int id = checkTexture(L, 1), frame = checkTexture(L, 2);
  if (!id || !frame) luaL_error(L, "bad texture");
  render3d_getTexture(id)->frame = frame;
  return 0;
}


int l_graphics3d_setTextureOffset(lua_State *L) {
  /* setTextureOffset(texture, u, v): moves the texture, in pixels */
  texture3d_t *t = render3d_getTexture(luaL_checkinteger(L, 1));
  if (!t) luaL_argerror(L, 1, "bad texture");
  /* Textures repeat at least every 256 pixels */
  t->offsetu = fmod(luaL_checknumber(L, 2), 256) * 65536;
  t->offsetv = fmod(luaL_checknumber(L, 3), 256) * 65536;
  return 0;
}


int l_graphics3d_prepareWater(lua_State *L) {
  if (!render3d_prepareBlend(luaL_checkinteger(L, 1))) {
    luaL_argerror(L, 1, "bad texture");
  }
  return 0;
}


static int meshError(lua_State *L, mesh3d_t *m, const char *msg) {
  free(m->verts);
  free(m->faces);
  return luaL_error(L, "%s", msg);
}


static double tableNumber(lua_State *L, int idx, int i, int *ok) {
  double res;
  lua_rawgeti(L, idx, i);
  if (!lua_isnumber(L, -1)) *ok = 0;
  res = lua_tonumber(L, -1);
  lua_pop(L, 1);
  return res;
}


int l_graphics3d_newMesh(lua_State *L) {
  /* newMesh(vertices, faces): vertices is a flat list of x, y, z. Each face
   * is a table with the numbers of its corners (convex, clockwise as seen from
   * outside), `texture` and optionally `uv` with the texture coordinates (in
   * pixels) of the first three corners */
  mesh3d_t m;
  int i, k, ok = 1;
  luaL_checktype(L, 1, LUA_TTABLE);
  luaL_checktype(L, 2, LUA_TTABLE);
  memset(&m, 0, sizeof(m));
  m.vertCount = lua_rawlen(L, 1) / 3;
  m.faceCount = lua_rawlen(L, 2);
  if (m.vertCount < 3 || m.vertCount > 256) luaL_argerror(L, 1, "bad number of vertices");
  if (m.faceCount < 1 || m.faceCount > 128) luaL_argerror(L, 2, "bad number of faces");
  m.verts = malloc(m.vertCount * 3 * sizeof(float));
  m.faces = calloc(m.faceCount, sizeof(face3d_t));
  if (!m.verts || !m.faces) return meshError(L, &m, "out of memory");

  m.top = -1e9f;
  m.bottom = 1e9f;
  for (i = 0; i < m.vertCount; i++) {
    float *v = m.verts + i * 3, r;
    for (k = 0; k < 3; k++) v[k] = tableNumber(L, 1, i * 3 + k + 1, &ok);
    r = sqrt(v[0] * v[0] + v[1] * v[1]);
    if (r > m.radius) m.radius = r;
    if (v[2] > m.top) m.top = v[2];
    if (v[2] < m.bottom) m.bottom = v[2];
  }

  for (i = 0; i < m.faceCount && ok; i++) {
    face3d_t *f = &m.faces[i];
    const float *a, *b, *c;
    float e1[3], e2[3], n[3], len, uv[6], det;
    lua_rawgeti(L, 2, i + 1);
    if (!lua_istable(L, -1)) return meshError(L, &m, "bad face");
    f->count = lua_rawlen(L, -1);
    if (f->count < 3 || f->count > RENDER3D_MAX_VERTS) {
      return meshError(L, &m, "bad number of corners");
    }
    for (k = 0; k < f->count; k++) {
      int v = tableNumber(L, -1, k + 1, &ok);
      if (v < 1 || v > m.vertCount) return meshError(L, &m, "bad vertex");
      f->index[k] = v - 1;
    }
    lua_getfield(L, -1, "texture");
    f->tex = lua_tointeger(L, -1);
    lua_pop(L, 1);
    if (!render3d_getTexture(f->tex)) return meshError(L, &m, "bad texture");

    a = m.verts + f->index[0] * 3;
    b = m.verts + f->index[1] * 3;
    c = m.verts + f->index[2] * 3;
    for (k = 0; k < 3; k++) { e1[k] = b[k] - a[k]; e2[k] = c[k] - a[k]; }
    /* Outwards for clockwise corners, as y points south */
    n[0] = e1[1] * e2[2] - e1[2] * e2[1];
    n[1] = e1[2] * e2[0] - e1[0] * e2[2];
    n[2] = e1[0] * e2[1] - e1[1] * e2[0];
    len = sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
    if (len < 1e-9f) return meshError(L, &m, "face without area");
    for (k = 0; k < 3; k++) f->normal[k] = n[k] / len;

    lua_getfield(L, -1, "uv");
    if (lua_istable(L, -1)) {
      for (k = 0; k < 6; k++) uv[k] = tableNumber(L, -1, k + 1, &ok);
    } else {
      /* 64 pixels per unit with the first corner at 0, 0 and the texture
       * horizontal along the first edge */
      float l1 = sqrt(e1[0] * e1[0] + e1[1] * e1[1] + e1[2] * e1[2]), d = 0, l2;
      for (k = 0; k < 3; k++) d += e1[k] * e2[k] / l1;
      l2 = e2[0] * e2[0] + e2[1] * e2[1] + e2[2] * e2[2] - d * d;
      uv[0] = uv[1] = uv[3] = 0;
      uv[2] = l1 * RENDER3D_TEXELS;
      uv[4] = d * RENDER3D_TEXELS;
      uv[5] = sqrt(l2 > 0 ? l2 : 0) * RENDER3D_TEXELS;
    }
    lua_pop(L, 1);
    /* Directions of u and v on the face */
    det = (uv[2] - uv[0]) * (uv[5] - uv[1]) - (uv[4] - uv[0]) * (uv[3] - uv[1]);
    if (fabs(det) < 1e-6f) return meshError(L, &m, "bad texture coordinates");
    for (k = 0; k < 3; k++) {
      f->s[k] = (e1[k] * (uv[5] - uv[1]) - e2[k] * (uv[3] - uv[1])) / det;
      f->t[k] = (e2[k] * (uv[2] - uv[0]) - e1[k] * (uv[4] - uv[0])) / det;
      f->origin[k] = a[k] - f->s[k] * uv[0] - f->t[k] * uv[1];
    }
    lua_pop(L, 1);
  }
  if (!ok) return meshError(L, &m, "expected a number");
  i = render3d_newMesh(&m);
  if (!i) return meshError(L, &m, "too many meshes");
  lua_pushinteger(L, i);
  return 1;
}


int l_graphics3d_setShade(lua_State *L) {
  int rgb[3];
  static const int def[] = { 0, 0, 0 };
  color_check(L, 1, def, rgb);
  render3d_setShade(rgb[0], rgb[1], rgb[2]);
  return 0;
}


int l_graphics3d_setGlow(lua_State *L) {
  /* setGlow(red, green, blue): the color isn't darkened */
  render3d_setGlow(color_check(L, 1, NULL, NULL), 1);
  return 0;
}


int l_graphics3d_setFilter(lua_State *L) {
  static const char *names[] = { "nearest", "dither", NULL };
  render3d_setFilter(luaL_checkoption(L, 1, "dither", names));
  return 0;
}


int l_graphics3d_setDetail(lua_State *L) {
  static const char *names[] = { "high", "low", NULL };
  render3d_setDetail(luaL_checkoption(L, 1, "high", names) + 1);
  return 0;
}


int luaopen_world3d(lua_State *L) {
  luaL_Reg reg[] = {
    { "__gc",             l_world3d_gc                },
    { "getDimensions",    l_world3d_getDimensions     },
    { "setCell",          l_world3d_setCell           },
    { "getCell",          l_world3d_getCell           },
    { "setFloor",         l_world3d_setFloor          },
    { "getFloor",         l_world3d_getFloor          },
    { "setCeiling",       l_world3d_setCeiling        },
    { "getCeiling",       l_world3d_getCeiling        },
    { "setTextures",      l_world3d_setTextures       },
    { "setWall",          l_world3d_setWall           },
    { "setWater",         l_world3d_setWater          },
    { "getWater",         l_world3d_getWater          },
    { "isSeen",           l_world3d_isSeen            },
    { "setSeen",          l_world3d_setSeen           },
    { "setDoor",          l_world3d_setDoor           },
    { "setDoorOpen",      l_world3d_setDoorOpen       },
    { "getDoorOpen",      l_world3d_getDoorOpen       },
    { "addLight",         l_world3d_addLight          },
    { "clearLights",      l_world3d_clearLights       },
    { "bakeLights",       l_world3d_bakeLights        },
    { "setDynamicLight",  l_world3d_setDynamicLight   },
    { "setTorch",         l_world3d_setTorch          },
    { "setFog",           l_world3d_setFog            },
    { "getLight",         l_world3d_getLight          },
    { "newSprite",        l_world3d_newSprite         },
    { "newModel",         l_world3d_newModel          },
    { "removeObject",     l_world3d_removeObject      },
    { "setPosition",      l_world3d_setPosition       },
    { "getPosition",      l_world3d_getPosition       },
    { "setAngle",         l_world3d_setAngle          },
    { "setSize",          l_world3d_setSize           },
    { "setTexture",       l_world3d_setObjectTexture  },
    { "setVisible",       l_world3d_setVisible        },
    { "setBright",        l_world3d_setBright         },
    { "setSolid",         l_world3d_setSolid          },
    { "move",             l_world3d_move              },
    { "raycast",          l_world3d_raycast           },
    { "pick",             l_world3d_pick              },
    { "project",          l_world3d_project           },
    { "setCamera",        l_world3d_setCamera         },
    { "draw",             l_world3d_draw              },
    { "getStats",         l_world3d_getStats          },
    { 0, 0 },
  };
  luaobj_newclass(L, CLASS_NAME, NULL, l_graphics3d_newWorld, reg);
  return 1;
}


int luaopen_graphics3d(lua_State *L) {
  luaL_Reg reg[] = {
    { "newWorld",         l_graphics3d_newWorld         },
    { "newTexture",       l_graphics3d_newTexture       },
    { "newMesh",          l_graphics3d_newMesh          },
    { "setTextureFrame",  l_graphics3d_setTextureFrame  },
    { "setTextureOffset", l_graphics3d_setTextureOffset },
    { "prepareWater",     l_graphics3d_prepareWater     },
    { "setShade",         l_graphics3d_setShade         },
    { "setGlow",          l_graphics3d_setGlow          },
    { "setFilter",        l_graphics3d_setFilter        },
    { "setDetail",        l_graphics3d_setDetail        },
    { 0, 0 },
  };
  luaL_newlib(L, reg);
  return 1;
}
