// Areas, volumes and first moments of faces on any surface, by Green's theorem, and
// the length of any curve.
//
// The inner integral runs along one parameter of the surface and the outer one along
// the edges, both with an adaptive Gauss-Kronrod rule. Both are split at the knots, so
// each piece is smooth. Errors are compared with the size of the integrand and not
// with the integral, which can cancel to nothing but rounding noise.
namespace mass {
// The 15 point Kronrod rule that extends the 7 point Gauss rule.
constexpr std::array<double, 8> KRONROD_X{
    0.991455371120812639206854697526329, 0.949107912342758524526189684047851,
    0.864864423359769072789712788640926, 0.741531185599394439863864773280788,
    0.586087235467691130294144691693013, 0.405845151377397166906606412076961,
    0.207784955007898467600689403773245, 0};
constexpr std::array<double, 8> KRONROD_W{
    0.022935322010529224963732008058970, 0.063092092629978553290700663189204,
    0.104790010322250183839876322541518, 0.140653259715525918745189590510238,
    0.169004726639267902826583426598550, 0.190350578064785409913256402421014,
    0.204432940075298892414161999234649, 0.209482141084727828012999174891714};
constexpr std::array<double, 4> KRONROD_GAUSS{
    0.129484966168869693270611432679082, 0.279705391489276667901467771423780,
    0.381830050505118944950369775488975, 0.417959183673469387755102040816327};

// Calls use(t, weight, gauss weight) at the points of the rule on [a, b].
template <class F> bool kronrod(double a, double b, const F &use) {
  const double half = (b - a) / 2, middle = (a + b) / 2;
  for (int i = 0; i < 15; ++i) {
    const int k = i < 8 ? i : 14 - i;
    const double x = middle + (i < 8 ? -half : half) * KRONROD_X[k];
    if (!use(x, half * KRONROD_W[k], k % 2 == 1 ? half * KRONROD_GAUSS[k / 2] : 0))
      return false;
  }
  return true;
}
// The usual estimate of QUADPACK: the difference between both rules says how well the
// Gauss rule does, and the Kronrod rule is far better.
inline double kronrod_error(double difference, double size) {
  difference = std::abs(difference);
  if (size <= 0 || difference == 0)
    return difference;
  return size * std::min(1.0, std::pow(200 * difference / size, 1.5));
}

class SplineFace {
public:
  // Only the integrals [from, from + amount) have to converge.
  SplineFace(const TopoDS_Face &source, const gp_XYZ &origin, int from, int amount)
      : face(TopoDS::Face(source.Oriented(TopAbs_FORWARD))), surface(face, false),
        center(origin), wanted(from), beyond(from + amount) {}

  // Returns false when the boundary isn't closed or the integral doesn't converge.
  bool integrate(Sums &total) {
    TopLoc_Location location;
    BRep_Tool::Surface(face, location);
    if (!unit_scale(location) || !collect())
      return false;
    knots[0] = breaks(true);
    knots[1] = breaks(false);
    // Edges need more points for the same accuracy, so run along the side with fewer knots.
    inner = count(1) > count(0) ? 1 : 0;
    base = edges.front().start.Coord(inner + 1);
    std::vector<Piece> pieces;
    for (const auto &edge : edges) {
      join(edge.from, edge.start, edge.sign, total);
      join(edge.end, edge.to, edge.sign, total);
      if (!split(edge, pieces))
        return false;
    }
    for (auto &piece : pieces) {
      if (!rule(piece))
        return false;
      for (int k = 0; k < 3; ++k)
        scale[k] += piece.sums.size[k];
    }
    sizing = false;
    for (const auto &piece : pieces)
      if (!refine(piece, total, 0))
        return false;
    return true;
  }

private:
  struct Edge {
    Geom2dAdaptor_Curve curve;
    double first, last, sign;
    gp_XY start, end, from, to;
  };
  struct Piece {
    const Edge *edge;
    double first, last;
    Sums sums;
    std::array<double, COUNT> gauss{};
  };
  struct Part {
    double from, to;
    Sums sums;
    std::array<double, COUNT> gauss{};
  };
  static constexpr std::array<int, COUNT> POWER{0, 1, 1, 1, 1, 2, 2, 2};
  // About a second, on top of what a face with many knots needs anyway.
  static constexpr long LIMIT = 2'000'000;
  static constexpr std::size_t MOST_PIECES = 200'000;

  bool collect() {
    std::vector<std::array<TopoDS_Vertex, 2>> ends;
    gp_XY low(1, 1), high(-1, -1);
    low *= std::numeric_limits<double>::max();
    high *= std::numeric_limits<double>::max();
    for (TopoDS_Iterator it(face); it.More(); it.Next()) {
      const auto &wire = it.Value();
      if (wire.Orientation() != TopAbs_FORWARD && wire.Orientation() != TopAbs_REVERSED)
        continue;
      if (wire.ShapeType() != TopAbs_WIRE)
        return false;
      for (TopExp_Explorer at(wire, TopAbs_EDGE); at.More(); at.Next()) {
        const auto &shape = TopoDS::Edge(at.Current());
        if (shape.Orientation() != TopAbs_FORWARD && shape.Orientation() != TopAbs_REVERSED)
          continue;
        Edge edge;
        auto curve = BRep_Tool::CurveOnSurface(shape, face, edge.first, edge.last);
        if (curve.IsNull() || Precision::IsInfinite(edge.first) ||
            Precision::IsInfinite(edge.last))
          return false;
        edge.curve.Load(curve, edge.first, edge.last);
        edge.sign = shape.Orientation() == TopAbs_FORWARD ? 1 : -1;
        edge.start = edge.curve.Value(edge.first).XY();
        edge.end = edge.curve.Value(edge.last).XY();
        std::array<TopoDS_Vertex, 2> pair;
        TopExp::Vertices(TopoDS::Edge(shape.Oriented(TopAbs_FORWARD)), pair[0], pair[1]);
        if (pair[0].IsNull() || pair[1].IsNull())
          return false;
        for (int i = 0; i <= 4; ++i) {
          const auto point =
              edge.curve.Value(edge.first + (edge.last - edge.first) * i / 4).XY();
          for (int k = 1; k <= 2; ++k) {
            low.SetCoord(k, std::min(low.Coord(k), point.Coord(k)));
            high.SetCoord(k, std::max(high.Coord(k), point.Coord(k)));
          }
        }
        edges.push_back(edge);
        ends.push_back(pair);
      }
    }
    if (edges.empty())
      return false;
    // Edges may stop short of their common vertex by the modeling tolerance. Close the
    // gap by moving every end at a vertex to the first one. A vertex on a seam has an
    // end on either side, a full period apart.
    const gp_XY range = high - low;
    std::vector<std::tuple<TopoDS_Vertex, gp_XY, double>> corners;
    const auto place = [&](const TopoDS_Vertex &vertex, const gp_XY &point, double sign) {
      for (auto &[other, at, balance] : corners)
        if (other.IsSame(vertex) && std::abs(at.X() - point.X()) <= 0.01 * range.X() &&
            std::abs(at.Y() - point.Y()) <= 0.01 * range.Y()) {
          balance += sign;
          return at;
        }
      corners.emplace_back(vertex, point, sign);
      return point;
    };
    for (std::size_t i = 0; i < edges.size(); ++i) {
      edges[i].from = place(ends[i][0], edges[i].start, edges[i].sign);
      edges[i].to = place(ends[i][1], edges[i].end, -edges[i].sign);
    }
    // Every loop that arrives at a corner has to leave it.
    return std::all_of(corners.begin(), corners.end(),
                       [](const auto &corner) { return std::get<2>(corner) == 0; });
  }

  std::vector<double> breaks(bool along_u) {
    const int count = along_u ? surface.NbUIntervals(GeomAbs_CN) : surface.NbVIntervals(GeomAbs_CN);
    TColStd_Array1OfReal values(1, count + 1);
    if (along_u)
      surface.UIntervals(values, GeomAbs_CN);
    else
      surface.VIntervals(values, GeomAbs_CN);
    period[along_u ? 0 : 1] = along_u ? (surface.IsUPeriodic() ? surface.UPeriod() : 0)
                                      : (surface.IsVPeriodic() ? surface.VPeriod() : 0);
    std::vector<double> result;
    for (int i = values.Lower(); i <= values.Upper(); ++i)
      if (!Precision::IsInfinite(values(i)))
        result.push_back(values(i));
    return result;
  }
  int count(int side) const {
    double low = std::numeric_limits<double>::max(), high = -low;
    for (const auto &edge : edges)
      for (const auto &point : {edge.start, edge.end}) {
        low = std::min(low, point.Coord(side + 1));
        high = std::max(high, point.Coord(side + 1));
      }
    return between(side, low, high).size();
  }
  // The knots strictly inside (a, b), in order. Those of a periodic surface repeat.
  std::vector<double> between(int side, double a, double b) const {
    std::vector<double> result;
    const auto &values = knots[side];
    if (values.empty())
      return result;
    const double step = period[side];
    const double turn = step > 0 ? std::floor((a - values.front()) / step) : 0;
    const int turns = step > 0 ? static_cast<int>(std::ceil((b - a) / step)) + 1 : 0;
    for (int i = 0; i <= turns; ++i)
      for (double value : values) {
        value += (turn + i) * step;
        if (value > a && value < b && (result.empty() || value > result.back()))
          result.push_back(value);
      }
    return result;
  }

  // Adds the pieces of an edge between its own knots and where it crosses a surface knot.
  // Returns false if there are too many to keep.
  bool split(const Edge &edge, std::vector<Piece> &pieces) const {
    const int amount = edge.curve.NbIntervals(GeomAbs_CN);
    TColStd_Array1OfReal own(1, amount + 1);
    edge.curve.Intervals(own, GeomAbs_CN);
    for (int i = 1; i <= amount; ++i) {
      std::vector<double> cuts{own(i), own(i + 1)};
      const auto stops = turns(edge.curve, own(i), own(i + 1));
      for (std::size_t k = 1; k < stops.size(); ++k) {
        const double a = stops[k - 1], b = stops[k];
        const gp_XY before = edge.curve.Value(a).XY(), after = edge.curve.Value(b).XY();
        for (int side = 0; side < 2; ++side) {
          const double p = before.Coord(side + 1), q = after.Coord(side + 1);
          for (double knot : between(side, std::min(p, q), std::max(p, q)))
            cuts.push_back(crossing(edge.curve, side, knot, a, b, p < q));
          if (pieces.size() + cuts.size() > MOST_PIECES)
            return false;
        }
      }
      std::sort(cuts.begin(), cuts.end());
      for (std::size_t k = 1; k < cuts.size(); ++k)
        if (cuts[k] > cuts[k - 1])
          pieces.push_back({&edge, cuts[k - 1], cuts[k], {}, {}});
    }
    return true;
  }
  // Divides a smooth piece of a curve where it turns back in U or V. A curve could cross
  // a knot twice between two other points, and nothing would show it.
  static std::vector<double> turns(const Geom2dAdaptor_Curve &curve, double first, double last) {
    if (curve.GetType() == GeomAbs_Line)
      return {first, last};
    constexpr int STEPS = 16;
    const auto slope = [&](double t) {
      gp_Pnt2d point;
      gp_Vec2d tangent;
      curve.D1(t, point, tangent);
      return tangent.XY();
    };
    std::vector<double> result{first};
    gp_XY before = slope(first);
    for (int k = 1; k <= STEPS; ++k) {
      const double from = first + (last - first) * (k - 1) / STEPS;
      const double to = k == STEPS ? last : first + (last - first) * k / STEPS;
      const gp_XY after = slope(to);
      for (int side = 1; side <= 2; ++side) {
        if (before.Coord(side) * after.Coord(side) >= 0)
          continue;
        double a = from, b = to;
        for (int i = 0; i < 50; ++i) {
          const double middle = (a + b) / 2;
          (slope(middle).Coord(side) * before.Coord(side) > 0 ? a : b) = middle;
        }
        result.push_back(a);
      }
      result.push_back(to);
      before = after;
    }
    std::sort(result.begin(), result.end());
    return result;
  }
  static double crossing(const Geom2dAdaptor_Curve &curve, int side, double knot, double a,
                         double b, bool rising) {
    if (curve.GetType() == GeomAbs_Line) {
      const double p = curve.Value(a).Coord(side + 1), q = curve.Value(b).Coord(side + 1);
      return a + (b - a) * (knot - p) / (q - p);
    }
    for (int i = 0; i < 50; ++i) {
      const double middle = (a + b) / 2;
      ((curve.Value(middle).Coord(side + 1) < knot) == rising ? a : b) = middle;
    }
    return (a + b) / 2;
  }

  void join(const gp_XY &from, const gp_XY &to, double sign, Sums &total) {
    const int outer = 2 - inner;
    const double rise = to.Coord(outer) - from.Coord(outer);
    if (rise == 0)
      return;
    const gp_XY middle = (from + to) / 2;
    total.add(segment(base, middle.Coord(inner + 1), middle.Coord(outer)).sums,
              (inner == 0 ? sign : -sign) * rise);
  }

  bool rule(Piece &piece) {
    const int outer = 2 - inner;
    return kronrod(piece.first, piece.last, [&](double t, double weight, double gauss) {
      gp_Pnt2d point;
      gp_Vec2d tangent;
      piece.edge->curve.D1(t, point, tangent);
      const double slope = tangent.Coord(outer) * (inner == 0 ? 1 : -1) * piece.edge->sign;
      const double at = point.Coord(inner + 1);
      if (slope == 0 || at == base)
        return true;
      Sums row;
      if (!line(at, point.Coord(outer), row))
        return false;
      piece.sums.add(row, weight * slope);
      for (int i = 0; i < COUNT; ++i)
        piece.gauss[i] += gauss * slope * row.value[i];
      for (int k = 0; k < 3; ++k)
        piece.sums.size[k] += std::abs(weight * slope) * row.size[k];
      return true;
    });
  }
  bool refine(const Piece &piece, Sums &total, int depth) {
    if (converged(piece.sums, piece.gauss, scale, 1e-11)) {
      total.add(piece.sums);
      return true;
    }
    if (depth == 40 || exhausted())
      return false;
    const double middle = (piece.first + piece.last) / 2;
    for (const auto &[a, b] : {std::pair(piece.first, middle), std::pair(middle, piece.last)}) {
      Piece half{piece.edge, a, b, {}, {}};
      if (!rule(half) || !refine(half, total, depth + 1))
        return false;
    }
    return true;
  }
  bool exhausted() const { return evaluations > LIMIT + 4 * needed; }
  bool converged(const Sums &sums, const std::array<double, COUNT> &gauss,
                 const std::array<double, 3> &reference, double tolerance) const {
    for (int i = wanted; i < beyond; ++i)
      if (kronrod_error(sums.value[i] - gauss[i], sums.size[POWER[i]]) >
          tolerance * reference[POWER[i]])
        return false;
    return true;
  }

  // Integrates over the inner parameter from the base to an edge.
  bool line(double to, double across, Sums &row) {
    std::vector<double> cuts = between(inner, std::min(base, to), std::max(base, to));
    if (to < base)
      std::reverse(cuts.begin(), cuts.end());
    cuts.push_back(to);
    if (sizing)
      needed += 15 * static_cast<long>(cuts.size());
    std::vector<Part> parts;
    double from = base;
    std::array<double, 3> size{};
    for (double cut : cuts) {
      parts.push_back(segment(from, cut, across));
      for (int k = 0; k < 3; ++k)
        size[k] += parts.back().sums.size[k];
      from = cut;
    }
    // The longest line so far sets the accuracy, since short ones add little.
    for (int k = 0; k < 3; ++k)
      longest[k] = std::max(longest[k], size[k]);
    for (const auto &part : parts)
      if (!refine(part, across, row, 0))
        return false;
    return true;
  }
  bool refine(const Part &part, double across, Sums &row, int depth) {
    if (converged(part.sums, part.gauss, longest, 1e-12)) {
      row.add(part.sums);
      for (int k = 0; k < 3; ++k)
        row.size[k] += part.sums.size[k];
      return true;
    }
    if (depth == 40 || exhausted())
      return false;
    const double middle = (part.from + part.to) / 2;
    return refine(segment(part.from, middle, across), across, row, depth + 1) &&
           refine(segment(middle, part.to, across), across, row, depth + 1);
  }
  Part segment(double from, double to, double across) {
    Part part{from, to, {}, {}};
    auto &sums = part.sums;
    evaluations += 15;
    kronrod(from, to, [&](double t, double weight, double low) {
      gp_Pnt at;
      gp_Vec du, dv;
      if (inner == 0)
        surface.D1(t, across, at, du, dv);
      else
        surface.D1(across, t, at, du, dv);
      const gp_XYZ point = at.XYZ() - center, normal = du.XYZ().Crossed(dv.XYZ());
      const double area = normal.Modulus(), height = point.Dot(normal);
      const std::array<double, COUNT> value{area,
                                            area * point.X(),
                                            area * point.Y(),
                                            area * point.Z(),
                                            height / 3,
                                            height * point.X() / 4,
                                            height * point.Y() / 4,
                                            height * point.Z() / 4};
      for (int i = 0; i < COUNT; ++i) {
        sums.value[i] += weight * value[i];
        part.gauss[i] += low * value[i];
      }
      const double far = point.Modulus(), amount = std::abs(weight) * area;
      sums.size[0] += amount;
      sums.size[1] += amount * far;
      sums.size[2] += amount * far * far;
      return true;
    });
    return part;
  }

  TopoDS_Face face;
  BRepAdaptor_Surface surface;
  gp_XYZ center;
  int wanted, beyond, inner = 0;
  double base = 0;
  std::vector<Edge> edges;
  std::array<std::vector<double>, 2> knots;
  std::array<double, 2> period{};
  std::array<double, 3> scale{}, longest{};
  bool sizing = true;
  long evaluations = 0, needed = 0;
};

// Adds the length of a curve. Returns false if it doesn't converge.
bool arc_length(const Adaptor3d_Curve &curve, double &total) {
  struct Piece {
    double from, to, length, gauss;
  };
  if (Precision::IsInfinite(curve.FirstParameter()) ||
      Precision::IsInfinite(curve.LastParameter()))
    return false;
  const auto measure = [&](double from, double to) {
    Piece piece{from, to, 0, 0};
    kronrod(from, to, [&](double t, double weight, double gauss) {
      gp_Pnt point;
      gp_Vec tangent;
      curve.D1(t, point, tangent);
      piece.length += weight * tangent.Magnitude();
      piece.gauss += gauss * tangent.Magnitude();
      return true;
    });
    return piece;
  };
  TColStd_Array1OfReal knots(1, curve.NbIntervals(GeomAbs_CN) + 1);
  curve.Intervals(knots, GeomAbs_CN);
  std::vector<Piece> open;
  double size = 0, sum = 0;
  // Start with halves. A curve can fold back between the points of the whole piece.
  for (int i = knots.Lower(); i < knots.Upper(); ++i) {
    const double middle = (knots(i) + knots(i + 1)) / 2;
    for (const auto &[from, to] : {std::pair(knots(i), middle), std::pair(middle, knots(i + 1))}) {
      open.push_back(measure(from, to));
      size += open.back().length;
    }
  }
  for (int splits = 0; !open.empty();) {
    const Piece piece = open.back();
    open.pop_back();
    if (kronrod_error(piece.length - piece.gauss, piece.length) <= 1e-12 * size) {
      sum += piece.length;
      continue;
    }
    if (++splits > 20'000)
      return false;
    const double middle = (piece.from + piece.to) / 2;
    open.push_back(measure(piece.from, middle));
    open.push_back(measure(middle, piece.to));
  }
  total += sum;
  return true;
}
} // namespace mass
