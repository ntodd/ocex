// Areas, volumes and first moments of faces, by Green's theorem.
//
// The integral of f over a trimmed domain equals the boundary integral of
// F dv, where F(u, v) is the integral of f from a fixed u. On planes, cylinders,
// cones, spheres and tori, f is a low polynomial or trigonometric polynomial, so
// a fixed Gauss rule integrates it to rounding. Other surfaces use OCCT's
// adaptive integrators, which cost far more and stall on moments that cancel.
namespace mass {
// Area, its first moments, volume of the cone to the origin, its first moments.
constexpr int COUNT = 8;
struct Sums {
  std::array<double, COUNT> value{};
  // The same integrals without cancellation, by power of distance from the origin.
  std::array<double, 3> size{};
  Sums &add(const Sums &other, double weight = 1) {
    for (int i = 0; i < COUNT; ++i)
      value[i] += weight * other.value[i];
    return *this;
  }
};

template <int N> struct Gauss {
  std::array<double, N> x, w;
  Gauss(const std::array<double, N> &nodes, const std::array<double, N> &weights)
      : x(nodes), w(weights) {}
  Gauss() {
    for (int i = 0; i < N; ++i) {
      double z = std::cos(M_PI * (i + 0.75) / (N + 0.5)), slope = 1;
      for (int pass = 0; pass < 100; ++pass) {
        double p = 1, before = 0;
        for (int k = 0; k < N; ++k) {
          double next = ((2 * k + 1) * z * p - k * before) / (k + 1);
          before = p;
          p = next;
        }
        slope = N * (z * p - before) / (z * z - 1);
        double step = p / slope;
        z -= step;
        if (std::abs(step) < 1e-16)
          break;
      }
      x[i] = z;
      w[i] = 2 / ((1 - z * z) * slope * slope);
    }
  }
};
template <int N> const Gauss<N> &gauss() {
  static const Gauss<N> rule;
  return rule;
}
const Gauss<1> &midpoint() {
  static const Gauss<1> rule({0}, {2});
  return rule;
}

// An imported location can scale its geometry, but not the parameters of it.
bool unit_scale(const TopLoc_Location &location) {
  return location.IsIdentity() ||
         std::abs(location.Transformation().ScaleFactor() - 1) <= 1e-12;
}

class Face {
public:
  Face(const TopoDS_Face &source, const gp_Pnt &origin)
      : face(TopoDS::Face(source.Oriented(TopAbs_FORWARD))), surface(face, false) {
    gp_Ax3 axes;
    switch (surface.GetType()) {
    case GeomAbs_Plane:
      axes = surface.Plane().Position();
      break;
    case GeomAbs_Cylinder:
      axes = surface.Cylinder().Position();
      radius = surface.Cylinder().Radius();
      break;
    case GeomAbs_Cone:
      axes = surface.Cone().Position();
      radius = surface.Cone().RefRadius();
      sine = std::sin(surface.Cone().SemiAngle());
      cosine = std::cos(surface.Cone().SemiAngle());
      break;
    case GeomAbs_Sphere:
      axes = surface.Sphere().Position();
      radius = surface.Sphere().Radius();
      break;
    case GeomAbs_Torus:
      axes = surface.Torus().Position();
      radius = surface.Torus().MajorRadius();
      minor = surface.Torus().MinorRadius();
      supported = radius > minor;
      break;
    default:
      supported = false;
    }
    TopLoc_Location location;
    BRep_Tool::Surface(face, location);
    supported = supported && face.NbChildren() > 0 && unit_scale(location);
    corner = axes.Location().XYZ();
    center = corner - origin.XYZ();
    x = axes.XDirection().XYZ();
    y = axes.YDirection().XYZ();
    z = axes.Direction().XYZ();
    hand = axes.Direct() ? 1 : -1;
  }

  // Returns false when the face needs OCCT's integrator.
  bool integrate(Sums &total) {
    if (!supported)
      return false;
    for (TopoDS_Iterator it(face); it.More(); it.Next()) {
      const auto &wire = it.Value();
      if (wire.Orientation() != TopAbs_FORWARD && wire.Orientation() != TopAbs_REVERSED)
        continue;
      if (wire.ShapeType() != TopAbs_WIRE || !integrate(wire, total))
        return false;
    }
    // Past the apex of a cone the area density changes sign, so it isn't a polynomial.
    return based && (narrow >= -1e-9 || wide <= 1e-9);
  }

private:
  bool integrate(const TopoDS_Shape &wire, Sums &total) {
    gp_XY gap(0, 0), low(1, 1), high(-1, -1);
    low *= std::numeric_limits<double>::max();
    high *= std::numeric_limits<double>::max();
    for (TopExp_Explorer it(wire, TopAbs_EDGE); it.More(); it.Next()) {
      const auto &edge = TopoDS::Edge(it.Current());
      if (edge.Orientation() != TopAbs_FORWARD && edge.Orientation() != TopAbs_REVERSED)
        continue;
      double first, last;
      auto geometry = BRep_Tool::CurveOnSurface(edge, face, first, last);
      if (geometry.IsNull() || Precision::IsInfinite(first) || Precision::IsInfinite(last))
        return false;
      Geom2dAdaptor_Curve curve(geometry, first, last);
      const double sign = edge.Orientation() == TopAbs_FORWARD ? 1 : -1;
      TopoDS_Vertex vertices[2];
      TopExp::Vertices(TopoDS::Edge(edge.Oriented(TopAbs_FORWARD)), vertices[0], vertices[1]);
      if (vertices[0].IsNull() || vertices[1].IsNull())
        return false;
      const auto start = curve.Value(first).XY(), end = curve.Value(last).XY();
      if (!based) {
        base = start.X();
        based = true;
      }
      // Edges may stop short of their common vertex by the modeling tolerance.
      // On a small face, or far from the base, even that gap adds a visible area.
      // Joining both ends to the vertex closes it, wherever the base is.
      const auto from = place(vertices[0], start), to = place(vertices[1], end);
      if (!join(from, start, sign, total) || !boundary(curve, first, last, sign, total) ||
          !join(end, to, sign, total))
        return false;
      gap += (to - from) * sign;
      for (const auto &point : {from, to})
        for (int i = 1; i <= 2; ++i) {
          low.SetCoord(i, std::min(low.Coord(i), point.Coord(i)));
          high.SetCoord(i, std::max(high.Coord(i), point.Coord(i)));
        }
      if (surface.GetType() == GeomAbs_Cone && !reaches(curve, start, end))
        return false;
    }
    // Green's theorem needs closed loops. A loop around a cylinder without a
    // seam edge is open in the parameters of the surface.
    return std::abs(gap.X()) <= 1e-9 * (high.X() - low.X()) &&
           std::abs(gap.Y()) <= 1e-9 * (high.Y() - low.Y());
  }

  // Parameters of a vertex, on the turn of a periodic surface nearest to a point.
  gp_XY place(const TopoDS_Vertex &vertex, const gp_XY &near) const {
    const gp_XYZ offset = BRep_Tool::Pnt(vertex).XYZ() - corner;
    const double a = offset.Dot(x), b = offset.Dot(y), height = offset.Dot(z);
    const auto type = surface.GetType();
    if (type == GeomAbs_Plane)
      return gp_XY(a, b);
    const auto turn = [](double angle, double target) {
      return angle + 2 * M_PI * std::round((target - angle) / (2 * M_PI));
    };
    // The angle of a point past the apex of a cone is on the opposite side.
    const bool opposite = type == GeomAbs_Cone && radius + near.Y() * sine < 0;
    const double far = std::hypot(a, b), reach = opposite ? -far : far;
    double v = height;
    if (type == GeomAbs_Cone)
      v = height * cosine + (reach - radius) * sine;
    else if (type == GeomAbs_Sphere)
      v = std::atan2(height, far);
    else if (type == GeomAbs_Torus)
      v = turn(std::atan2(height, far - radius), near.Y());
    // Every angle fits a pole or an apex.
    const double u = far <= Precision::Confusion()
                         ? near.X()
                         : turn(opposite ? std::atan2(-b, -a) : std::atan2(b, a), near.X());
    return gp_XY(u, v);
  }
  bool join(const gp_XY &from, const gp_XY &to, double sign, Sums &total) {
    if (surface.GetType() == GeomAbs_Plane) {
      segment(from, to, sign, total);
      return true;
    }
    const double rise = to.Y() - from.Y();
    const gp_XY middle = (from + to) / 2;
    Sums row;
    if (rise != 0 && !inner(middle.X(), middle.Y(), row))
      return false;
    total.add(row, sign * rise);
    return true;
  }
  // Extends the range of signed radii of a cone by those of an edge.
  bool reaches(const Geom2dAdaptor_Curve &curve, const gp_XY &start, const gp_XY &end) {
    const auto extend = [this](double v) {
      narrow = std::min(narrow, radius + v * sine);
      wide = std::max(wide, radius + v * sine);
    };
    extend(start.Y());
    extend(end.Y());
    // A spline stays between its poles.
    if (curve.GetType() == GeomAbs_BSplineCurve) {
      const auto spline = curve.BSpline();
      for (int i = 1; i <= spline->NbPoles(); ++i)
        extend(spline->Pole(i).Y());
    } else if (curve.GetType() == GeomAbs_BezierCurve) {
      const auto spline = curve.Bezier();
      for (int i = 1; i <= spline->NbPoles(); ++i)
        extend(spline->Pole(i).Y());
    } else {
      return curve.GetType() == GeomAbs_Line;
    }
    return true;
  }
  // A straight edge of a plane. The integrand is quadratic, so Simpson's rule is
  // exact, and dividing last keeps simple dimensions free of rounding.
  void segment(const gp_XY &from, const gp_XY &to, double sign, Sums &total) {
    const double rise = sign * (to.Y() - from.Y());
    if (rise == 0)
      return;
    const gp_XY middle = (from + to) / 2;
    Sums sums;
    inner(midpoint(), from.X(), from.Y(), sums);
    Sums half;
    inner(midpoint(), middle.X(), middle.Y(), half);
    sums.add(half, 4);
    inner(midpoint(), to.X(), to.Y(), sums);
    for (int i = 0; i < COUNT; ++i)
      total.value[i] += sums.value[i] * rise / 6;
  }

  bool boundary(const Geom2dAdaptor_Curve &curve, double first, double last, double sign,
                Sums &total) {
    const auto type = surface.GetType();
    if (curve.GetType() == GeomAbs_Line) {
      const auto direction = curve.Line().Direction();
      if (direction.Y() == 0)
        return true;
      if (type == GeomAbs_Plane) {
        segment(curve.Value(first).XY(), curve.Value(last).XY(), sign, total);
        return true;
      }
      // Along the axis the integrand is a polynomial of at most degree three.
      if (direction.X() == 0 && (type == GeomAbs_Cylinder || type == GeomAbs_Cone)) {
        Sums sums;
        if (!rule(gauss<2>(), curve, first, last, sums))
          return false;
        total.add(sums, sign);
        return true;
      }
      return adaptive(curve, first, last, sign, total, 0);
    }
    // Knots limit smoothness, and a Gauss rule needs a smooth integrand.
    const int count = curve.NbIntervals(GeomAbs_CN);
    TColStd_Array1OfReal breaks(1, count + 1);
    curve.Intervals(breaks, GeomAbs_CN);
    for (int i = 1; i <= count; ++i)
      if (!adaptive(curve, breaks(i), breaks(i + 1), sign, total, 0))
        return false;
    return true;
  }

  bool adaptive(const Geom2dAdaptor_Curve &curve, double first, double last, double sign,
                Sums &total, int depth) {
    const double middle = (first + last) / 2;
    Sums whole, halves;
    if (!rule(gauss<16>(), curve, first, last, whole) ||
        !rule(gauss<16>(), curve, first, middle, halves) ||
        !rule(gauss<16>(), curve, middle, last, halves))
      return false;
    // A plane through the origin has no volume, only rounding noise, so compare
    // with the size of the integrand and not with the integral.
    constexpr std::array<int, COUNT> power{0, 1, 1, 1, 1, 2, 2, 2};
    bool converged = true;
    for (int i = 0; i < COUNT; ++i)
      converged = converged && std::abs(whole.value[i] - halves.value[i]) <=
                                   1e-12 * halves.size[power[i]] + 1e-300;
    if (converged) {
      total.add(halves, sign);
      return true;
    }
    return depth < 10 && adaptive(curve, first, middle, sign, total, depth + 1) &&
           adaptive(curve, middle, last, sign, total, depth + 1);
  }

  template <int N>
  bool rule(const Gauss<N> &outer, const Geom2dAdaptor_Curve &curve, double first, double last,
            Sums &sums) {
    const double half = (last - first) / 2, middle = (first + last) / 2;
    for (int i = 0; i < N; ++i) {
      gp_Pnt2d point;
      gp_Vec2d tangent;
      curve.D1(middle + half * outer.x[i], point, tangent);
      Sums row;
      if (!inner(point.X(), point.Y(), row))
        return false;
      const double weight = outer.w[i] * half * tangent.Y();
      sums.add(row, weight);
      for (int k = 0; k < 3; ++k)
        sums.size[k] += std::abs(weight) * row.size[k];
    }
    return true;
  }

  bool inner(double u, double v, Sums &row) {
    const double range = std::abs(u - base);
    if (surface.GetType() == GeomAbs_Plane)
      return inner(midpoint(), u, v, row); // The integrand is linear in u.
    if (range <= M_PI / 2)
      return inner(gauss<12>(), u, v, row);
    if (range <= 2 * M_PI + 1e-6)
      return inner(gauss<24>(), u, v, row);
    return range <= 4 * M_PI + 1e-6 && inner(gauss<40>(), u, v, row);
  }

  template <int N> bool inner(const Gauss<N> &rule, double u, double v, Sums &row) {
    const double half = (u - base) / 2, middle = (u + base) / 2;
    const auto type = surface.GetType();
    if (type != GeomAbs_Plane && (u != cached_u || N != cached_count)) {
      for (int i = 0; i < N; ++i) {
        const double angle = middle + half * rule.x[i];
        cosines[i] = std::cos(angle);
        sines[i] = std::sin(angle);
      }
      cached_u = u;
      cached_count = N;
    }
    // Every surface here is center + reach * radial + rise * axis, with the
    // normal along (across * radial + along * axis) * density.
    double reach = 0, rise = 0, across = 0, along = 0, density = 0;
    if (type == GeomAbs_Cylinder) {
      reach = density = radius;
      rise = v;
      across = 1;
    } else if (type == GeomAbs_Cone) {
      reach = density = radius + v * sine;
      rise = v * cosine;
      across = cosine;
      along = -sine;
    } else if (type != GeomAbs_Plane) {
      across = std::cos(v);
      along = std::sin(v);
      const double tube = type == GeomAbs_Sphere ? radius : minor;
      reach = (type == GeomAbs_Sphere ? 0 : radius) + tube * across;
      rise = tube * along;
      density = tube * reach;
    }
    for (int i = 0; i < N; ++i) {
      gp_XYZ point, normal;
      double area;
      if (type == GeomAbs_Plane) {
        point = center + x * (middle + half * rule.x[i]) + y * v;
        normal = x.Crossed(y);
        area = 1;
      } else {
        const gp_XYZ radial = x * cosines[i] + y * sines[i];
        point = center + radial * reach + z * rise;
        normal = (radial * across + z * along) * (density * hand);
        area = std::abs(density);
      }
      const double weight = rule.w[i] * half;
      const double height = point.Dot(normal);
      auto &sum = row.value;
      sum[0] += weight * area;
      sum[1] += weight * area * point.X();
      sum[2] += weight * area * point.Y();
      sum[3] += weight * area * point.Z();
      sum[4] += weight * height / 3;
      sum[5] += weight * height * point.X() / 4;
      sum[6] += weight * height * point.Y() / 4;
      sum[7] += weight * height * point.Z() / 4;
      const double far = point.Modulus(), amount = std::abs(weight) * area;
      row.size[0] += amount;
      row.size[1] += amount * far;
      row.size[2] += amount * far * far;
    }
    return true;
  }

  TopoDS_Face face;
  BRepAdaptor_Surface surface;
  bool supported = true, based = false;
  double base = 0, radius = 0, minor = 0, sine = 0, cosine = 1, hand = 1;
  double narrow = std::numeric_limits<double>::max(), wide = -narrow;
  gp_XYZ corner, center, x, y, z;
  double cached_u = std::numeric_limits<double>::quiet_NaN();
  int cached_count = 0;
  std::array<double, 40> cosines{}, sines{};
};
} // namespace mass
