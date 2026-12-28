// One orthographic scene per process. No OCCT resources or shared renderer state.
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <stdexcept>
#include <sys/resource.h>
#include <thread>
#include <unistd.h>
#include <vector>

namespace {
using namespace std;
using Clock = chrono::steady_clock;

void require(bool valid) {
  if (!valid)
    throw invalid_argument("invalid scene");
}

void read_exact(unsigned char *out, size_t n) {
  while (n) {
    auto got = read(STDIN_FILENO, out, n);
    if (got < 0 && errno == EINTR)
      continue;
    require(got > 0);
    n -= got;
    out += got;
  }
}

void write_exact(const unsigned char *data, size_t n) {
  while (n) {
    auto sent = write(STDOUT_FILENO, data, n);
    if (sent < 0 && errno == EINTR)
      continue;
    if (sent <= 0)
      throw runtime_error("closed output");
    n -= sent;
    data += sent;
  }
}

// Closing the Port closes stdin. Watch it even during BVH construction or a
// long shading pass. The only valid input after the single frame is cancellation.
void watch_parent() {
  unsigned char cancel;
  while (read(STDIN_FILENO, &cancel, 1) < 0 && errno == EINTR) {
  }
  std::_Exit(3);
}

struct V {
  double x = 0, y = 0, z = 0;
  double operator[](int i) const {
    return i == 0 ? x : i == 1 ? y : z;
  }
  V operator+(V b) const {
    return {x + b.x, y + b.y, z + b.z};
  }
  V operator-(V b) const {
    return {x - b.x, y - b.y, z - b.z};
  }
  V operator*(double k) const {
    return {x * k, y * k, z * k};
  }
  V operator*(V b) const {
    return {x * b.x, y * b.y, z * b.z};
  }
  V cross(V b) const {
    return {y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x};
  }
  double dot(V b) const {
    return x * b.x + y * b.y + z * b.z;
  }
  double length() const {
    return sqrt(dot(*this));
  }
  V unit() const {
    return *this * (1 / max(length(), 1e-30));
  }
};
V vmin(V a, V b) {
  return {min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)};
}
V vmax(V a, V b) {
  return {max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)};
}

double linear(uint8_t channel) {
  double c = channel / 255.0;
  return c <= .04045 ? c / 12.92 : pow((c + .055) / 1.055, 2.4);
}
uint8_t srgb(double value) {
  double c = clamp(value, 0., 1.);
  return uint8_t(lround(255 * (c <= .0031308 ? 12.92 * c : 1.055 * pow(c, 1. / 2.4) - .055)));
}

struct Frame {
  vector<uint8_t> bytes;
  size_t pos = 0;
  Frame() {
    uint8_t header[4];
    read_exact(header, 4);
    uint32_t n = 0;
    for (auto b : header)
      n = (n << 8) | b;
    require(n >= 128 && n <= 20 * 1024 * 1024);
    bytes.resize(n);
    read_exact(bytes.data(), n);
  }
  uint64_t bits(unsigned n) {
    require(bytes.size() - pos >= n);
    uint64_t v = 0;
    while (n--)
      v = (v << 8) | bytes[pos++];
    return v;
  }
  uint32_t word() {
    return bits(4);
  }
  int count(unsigned limit) {
    auto n = word();
    require(n && n <= limit);
    return int(n);
  }
  double scalar() {
    auto u = bits(8);
    double v;
    memcpy(&v, &u, 8);
    require(isfinite(v) && abs(v) <= 1.e15);
    return v;
  }
  V vec() {
    return {scalar(), scalar(), scalar()};
  }
  V color() {
    return {linear(bits(1)), linear(bits(1)), linear(bits(1))};
  }
};

struct Tri {
  V a, b, c, n, mid;
  int mat;
};
struct Node {
  V lo, hi;
  int a = 0, b = 0, l = -1, r = -1;
};

struct Sampler {
  uint32_t state;
  double sample() {
    state ^= state << 13;
    state ^= state >> 17;
    state ^= state << 5;
    return (state & 0xffffff) * (1. / 16777216.);
  }
};

// One randomly rotated Fibonacci spiral per shading point. Stratified
// heights and golden-angle spacing cover the sphere even in draft mode.
struct Directions {
  double phase, offset, step;
  Directions(Sampler &rng, int count)
      : phase(6.283185307179586 * rng.sample()), offset(rng.sample()), step(2. / count) {}
  V operator()(int i) const {
    double z = 1 - (i + offset) * step;
    double r = sqrt(max(0., 1 - z * z));
    double angle = phase + 2.399963229728653 * i;
    return {r * cos(angle), r * sin(angle), z};
  }
};

class Scene {
  vector<Tri> tris;
  vector<Node> tree;
  vector<V> base;
  int width, height, aa, samples, workers;
  V view, right, up, key, fill, rim;
  double ground, depth, extent, bias;
  const V background{linear(240), linear(245), linear(250)};

public:
  explicit Scene(Frame &f) {
    require(f.word() == 0x4f525401); // ORT, version 1
    width = f.count(2048);
    height = f.count(2048);
    int quality = f.count(2);
    aa = quality;
    samples = quality == 1 ? 6 : 16;
    workers = f.count(8);
    require(width * height <= 2097152 && uint64_t(width) * height * aa * aa * samples <= 67108864);
    view = f.vec();
    right = f.vec();
    up = f.vec();
    V center = f.vec();
    double span = f.scalar();
    require(span >= 1e-12 && abs(view.length() - 1) < 1e-7 && abs(right.length() - 1) < 1e-7 &&
            abs(up.length() - 1) < 1e-7 && abs(right.dot(up)) < 1e-7 &&
            (right.cross(up) - view).length() < 1e-7);
    int layers = f.count(64), vertexCount = 0, triangleCount = 0;
    for (int m = 0; m < layers; ++m) {
      base.push_back(f.color());
      int nv = f.count(500000 - vertexCount), nt = f.count(500000 - triangleCount);
      vertexCount += nv;
      triangleCount += nt;
      require(f.bytes.size() - f.pos >= 24u * nv + 12u * nt);
      vector<V> vertices(nv);
      for (auto &v : vertices) {
        v = (f.vec() - center) * (1 / span);
        require(v.length() <= 1e9);
      }
      auto vertex = [&]() {
        auto k = f.word();
        require(k < vertices.size());
        return vertices[k];
      };
      size_t start = tris.size();
      for (int i = 0; i < nt; ++i) {
        V a = vertex(), b = vertex(), c = vertex();
        V normal = (b - a).cross(c - a);
        // Tessellations can contain collapsed pole triangles.
        if (normal.length() > 1e-24)
          tris.push_back({a, b, c, normal.unit(), (a + b + c) * (1. / 3), m});
      }
      require(tris.size() > start);
    }
    require(f.pos == f.bytes.size());
    build(0, int(tris.size()));
    for (auto &t : tris) {
      t.b = t.b - t.a;
      t.c = t.c - t.a;
    }
    const Node &root = tree.front();
    extent = (root.hi - root.lo).length();
    bias = extent * 1e-6;
    ground = root.lo.z - bias;
    depth = max(root.lo.length(), root.hi.length()) + extent;
    key = (view * .55 + up * .91 - right * .78).unit();
    fill = (view * .57 + right * .92 + up * .28).unit();
    rim = (view * (-.63) + right * .72 + up * .9).unit();
  }

  vector<uint8_t> render() const {
    vector<uint8_t> pixels(width * height * 3);
    atomic<int> row{0};
    auto paint = [&] {
      for (int y; (y = row++) < height;) {
        for (int x = 0; x < width; ++x) {
          Sampler sampler{uint32_t(y * width + x + 1) * 2654435761u};
          V color{};
          for (int j = 0; j < aa; ++j)
            for (int i = 0; i < aa; ++i) {
              V o = view * depth + right * ((x - width * .5 + (i + .5) / aa) / width) +
                    up * ((height * .5 - y - (j + .5) / aa) / width);
              color = color + shade(o, sampler);
            }
          for (int k = 0; k < 3; ++k)
            pixels[(y * width + x) * 3 + k] = srgb(color[k] / (aa * aa));
        }
      }
    };
    vector<thread> pool;
    try {
      for (int i = 1; i < workers; ++i)
        pool.emplace_back(paint);
    } catch (...) {
      std::_Exit(1);
    }
    paint();
    for (auto &t : pool)
      t.join();
    return pixels;
  }

private:
  int build(int a, int b) {
    int idx = int(tree.size());
    tree.push_back({});
    Node n;
    n.a = a;
    n.b = b;
    n.lo = n.hi = tris[a].a;
    for (int i = a; i < b; ++i) {
      auto &t = tris[i];
      n.lo = vmin(n.lo, vmin(t.a, vmin(t.b, t.c)));
      n.hi = vmax(n.hi, vmax(t.a, vmax(t.b, t.c)));
    }
    if (b - a > 5) {
      V d = n.hi - n.lo;
      int axis = d.x > d.y ? 0 : 1;
      if (d.z > d[axis])
        axis = 2;
      int m = (a + b) / 2;
      nth_element(tris.begin() + a, tris.begin() + m, tris.begin() + b,
                  [axis](const Tri &x, const Tri &y) { return x.mid[axis] < y.mid[axis]; });
      n.l = build(a, m);
      n.r = build(m, b);
    }
    tree[idx] = n;
    return idx;
  }

  int trace(V o, V d, double &dist, bool any = false) const {
    // Median splits and at most 500k triangles bound depth below 20.
    int stack[32] = {0}, sp = 1, hit = -1;
    V inv = {d.x ? 1 / d.x : 1e30, d.y ? 1 / d.y : 1e30, d.z ? 1 / d.z : 1e30};
    while (sp) {
      const auto &n = tree[stack[--sp]];
      V a = (n.lo - o) * inv, b = (n.hi - o) * inv, lo = vmin(a, b), hi = vmax(a, b);
      if (max(max(lo.x, lo.y), max(0., lo.z)) > min(min(hi.x, hi.y), min(hi.z, dist)))
        continue;
      if (n.l != -1) {
        stack[sp++] = n.l;
        stack[sp++] = n.r;
        continue;
      }
      for (int i = n.a; i < n.b; ++i) {
        const auto &t = tris[i];
        V p = d.cross(t.c);
        double det = t.b.dot(p);
        if (abs(det) < 1e-24)
          continue;
        V s = o - t.a;
        double u = p.dot(s) / det;
        if (u < -1e-9 || u > 1.000000001)
          continue;
        V q = s.cross(t.b);
        double v = d.dot(q) / det;
        if (v < -1e-9 || u + v > 1.000000001)
          continue;
        double h = t.c.dot(q) / det;
        if (h > 0 && (h < dist || (h == dist && hit >= 0 && t.mat < tris[hit].mat))) {
          hit = i;
          dist = h;
          if (any)
            return i;
        }
      }
    }
    return hit;
  }

  V shade(V o, Sampler &rng) const {
    Directions lightSamples(rng, samples);
    V d = view * (-1);
    double dist = depth * 2;
    int id = trace(o, d, dist);
    if (id < 0) {
      if (d.z >= -.01)
        return background;
      V pt = o + d * ((ground - o.z) / d.z);
      double sum = 0;
      for (int i = 0; i < samples; ++i) {
        V l = (V{-.12, .05, 1} + lightSamples(i) * .82).unit();
        double h = extent;
        if (trace(pt, l, h) >= 0)
          sum += .78 / (1 + 7 * h / extent);
      }
      return background * (1 - sum / samples);
    }
    V n = tris[id].n;
    if (n.dot(d) > 0)
      n = n * (-1);
    V pt = o + d * dist + n * bias;
    Directions ambientSamples(rng, samples);
    double ao = 0, direct = 0;
    for (int i = 0; i < samples; ++i) {
      V ray = (n + ambientSamples(i)).unit();
      double h = .45 * extent;
      if (trace(pt, ray, h) >= 0)
        ao += 1 / (1 + 6 * h / extent);
      V light = (key + lightSamples(i) * .48).unit();
      double cosine = max(n.dot(light), 0.);
      h = 2 * extent;
      if (cosine > 0 && trace(pt, light, h, true) < 0)
        direct += cosine;
    }
    ao = 1 - ao / samples;
    direct /= samples;
    double nv = clamp(-n.dot(d), 0., 1.);
    V reflection = d + n * (nv * 2);
    auto sheen = [&](V h, int p) { return pow(max(0., reflection.dot(h)), p); };
    double sky = clamp(.32 + .65 * n.z, 0., 1.);
    double spec =
        .05 + sky * .26 + 1.3 * sheen(key, 18) + 1.7 * sheen(rim, 12) + .6 * sheen(fill, 17);
    double diffuse =
        (.21 + .14 * sky + .29 * max(0., fill.dot(n)) + .84 * max(0., rim.dot(n))) * ao * ao +
        .87 * direct;
    double fresnel = .055 + .525 * pow(1 - nv, 3.5);
    return base[tris[id].mat] * diffuse + V{.98, 1, 1.03} * (spec * fresnel * ao * ao);
  }
};

uint64_t peak_bytes() {
  struct rusage usage{};
  if (getrusage(RUSAGE_SELF, &usage))
    return 0;
#ifdef __APPLE__
  return usage.ru_maxrss;
#else
  return uint64_t(usage.ru_maxrss) * 1024;
#endif
}

void word(vector<uint8_t> &header, uint64_t value, int bytes) {
  for (int i = bytes - 1; i >= 0; --i)
    header.push_back(value >> (8 * i));
}
} // namespace

int main() try {
  Frame frame;
  thread(watch_parent).detach();
  auto start = Clock::now();
  Scene scene(frame);
  auto ready = Clock::now();
  auto pixels = scene.render();
  auto done = Clock::now();
  vector<uint8_t> header;
  word(header, 0x52474201, 4);
  word(header, pixels.size(), 4);
  word(header, chrono::duration_cast<chrono::microseconds>(ready - start).count(), 8);
  word(header, chrono::duration_cast<chrono::microseconds>(done - ready).count(), 8);
  word(header, peak_bytes(), 8);
  write_exact(header.data(), header.size());
  write_exact(pixels.data(), pixels.size());
  return 0;
} catch (const invalid_argument &) {
  return 2;
} catch (...) {
  return 1;
}
