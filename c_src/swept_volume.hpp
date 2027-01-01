// A material interval on a line parallel to travel extends from its own exit
// point. Projecting just the outermost outline would bridge distinct intervals.
namespace sweep {
using Shapes = std::vector<TopoDS_Shape>;

void add_prism(const TopoDS_Face &patch, const gp_Vec &travel, Shapes &tools) {
  // A reversed patch that contains its seam, as on the wall of a hole, makes an
  // invalid prism. OrientClosedSolid sets the final orientation either way.
  BRepPrimAPI_MakePrism prism(patch.Oriented(TopAbs_FORWARD), travel, true);
  require(prism.IsDone() && prism.Shape().ShapeType() == TopAbs_SOLID, "sweep_failed");
  auto solid = TopoDS::Solid(prism.Shape());
  require(BRepLib::OrientClosedSolid(solid) && valid(solid) &&
              solid_volume(solid) > 0,
          "sweep_failed");
  tools.push_back(solid);
}

void leading_patches(const TopoDS_Face &face, const gp_Vec &travel, Shapes &tools) {
  BRepAdaptor_Surface surface(face);
  const gp_Vec direction = travel.Normalized();
  const double sign = face.Orientation() == TopAbs_REVERSED ? -1.0 : 1.0;
  TopTools_ListOfShape dividers;
  auto plane = [&](const gp_Pnt &origin, const gp_Vec &normal) {
    dividers.Append(BRepBuilderAPI_MakeFace(gp_Pln(origin, gp_Dir(normal))).Face());
  };

  // Partition the trimmed face, not its UV bounds: the trim may have holes.
  // On each resulting patch the normal's component along travel has one sign.
  switch (surface.GetType()) {
  case GeomAbs_Plane: {
    const auto axes = surface.Plane().Position();
    const gp_Vec normal = gp_Vec(axes.XDirection()).Crossed(gp_Vec(axes.YDirection()));
    double advance = sign * normal.Dot(travel);
    if (advance > std::min(Precision::Confusion(), 1e-14 * travel.Magnitude())) {
      require(advance > Precision::Confusion(), "sweep_failed");
      add_prism(face, travel, tools);
    }
    return;
  }
  case GeomAbs_Cylinder: {
    const auto cylinder = surface.Cylinder();
    const gp_Vec axis(cylinder.Axis().Direction());
    const gp_Vec transverse = axis.Crossed(direction.Crossed(axis));
    const double width = transverse.Magnitude() * travel.Magnitude();
    if (width <= std::min(Precision::Confusion(), 1e-14 * travel.Magnitude()))
      return;
    require(width > Precision::Confusion(), "sweep_failed");
    const gp_Vec normal = transverse.Normalized();
    const double height = std::max(std::abs(surface.FirstVParameter()),
                                   std::abs(surface.LastVParameter()));
    require(std::abs(normal.Dot(axis)) * height <= Precision::Confusion(), "sweep_failed");
    plane(cylinder.Location(), normal);
    break;
  }
  case GeomAbs_Sphere:
    plane(surface.Sphere().Location(), direction);
    break;
  case GeomAbs_Cone: {
    const auto cone = surface.Cone();
    const gp_Vec axis(cone.Axis().Direction());
    // On the cone the radius grows as height * tan(angle). Substituting
    // that in n.dot(direction) = 0 gives a plane through the apex.
    const double slope = std::tan(cone.SemiAngle());
    const gp_Vec transverse = axis.Crossed(direction.Crossed(axis));
    if (transverse.Magnitude() > std::abs(slope * direction.Dot(axis)))
      plane(cone.Apex(), transverse - axis * (slope * slope * direction.Dot(axis)));
    break;
  }
  case GeomAbs_SurfaceOfExtrusion:
    if (direction.Crossed(gp_Vec(surface.Direction())).Magnitude() * travel.Magnitude() <=
        Precision::Confusion())
      return;
    throw Error{"unsupported_sweep_surface"};
  default:
    throw Error{"unsupported_sweep_surface"};
  }

  TopoDS_Shape split = face;
  if (!dividers.IsEmpty()) {
    TopTools_ListOfShape args;
    args.Append(face);
    BRepAlgoAPI_Splitter splitter;
    splitter.SetArguments(args);
    splitter.SetTools(dividers);
    splitter.SetNonDestructive(true);
    splitter.Build();
    require(splitter.IsDone() && !splitter.HasErrors(), "sweep_failed");
    require_complete(splitter);
    split = splitter.Shape();
    const double area = surface_area(face);
    require(std::abs(surface_area(split) - area) <= std::max(1e-8, area * 1e-7),
            "sweep_failed");
  }
  for (const auto &item : subshapes(split, TopAbs_FACE)) {
    const auto &patch = TopoDS::Face(item);
    gp_Pnt point;
    double u, v;
    require(BRepClass3d_SolidExplorer::FindAPointInTheFace(patch, point, u, v), "sweep_failed");
    gp_Vec du, dv;
    BRepAdaptor_Surface(patch).D1(u, v, point, du, dv);
    const double dot = sign * du.Crossed(dv).Normalized().Dot(direction);
    require(std::abs(dot) > Precision::Angular(), "sweep_failed");
    if (dot > 0)
      add_prism(patch, travel, tools);
  }
}

TopoDS_Shape volume(const TopoDS_Shape &source, const gp_Vec &travel) {
  require(std::isfinite(travel.Magnitude()));
  Shapes bodies;
  leaves(source, TopAbs_SOLID, bodies);
  require(!bodies.empty(), "empty_shape");
  Shapes tools;
  for (const auto &body : bodies) {
    const size_t count = tools.size();
    // MakePrism builds missing edge curves on its input before copying.
    for (const auto &face : subshapes(copy(body), TopAbs_FACE))
      leading_patches(TopoDS::Face(face), travel, tools);
    require(tools.size() > count, "sweep_failed");
  }
  tools.insert(tools.end(), bodies.begin() + 1, bodies.end());
  auto result = boolean_many<BRepAlgoAPI_Fuse>(bodies.front(), tools, true);
  Shapes solids;
  leaves(result, TopAbs_SOLID, solids);
  require(!solids.empty(), "sweep_failed");
  for (const auto &solid : solids)
    require(solid_volume(solid) > 0, "sweep_failed");
  return collection(solids);
}
} // namespace sweep
