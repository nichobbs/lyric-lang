typedef struct { float x, y, z; } Vec3;
typedef struct { double d; int i; } DI;
typedef struct { double a, b, c, d; } Big;

Vec3 vec3_scale(Vec3 v, float k) { Vec3 r = { v.x * k, v.y * k, v.z * k }; return r; }
float vec3_sum(Vec3 v) { return v.x + v.y + v.z; }
DI di_make(double d, int i) { DI r = { d, i }; return r; }
double di_sum(DI v) { return v.d + v.i; }
Big big_make(double s) { Big r = { s, s * 2, s * 3, s * 4 }; return r; }
double big_sum(Big v) { return v.a + v.b + v.c + v.d; }
Vec3 apply_vec(Vec3 (*f)(Vec3, float, void*), void* ud) { Vec3 v = { 1, 2, 3 }; return f(v, 2.0f, ud); }
double apply_big(Big (*f)(Big, void*), void* ud) { Big b = { 1, 2, 3, 4 }; Big r = f(b, ud); return r.a + r.b + r.c + r.d; }
