defmodule OCEx.Raytrace.Frame do
  @moduledoc false

  # All fields are big-endian. The native reader independently bounds
  # every count and validates the camera and vertex indices before use.
  def encode(
        %{width: w, height: h, view: view, right: right, up: up, center: center, span: span},
        layers,
        quality,
        threads
      )
      when w in 1..2048 and h in 1..2048 and is_list(layers) and length(layers) in 1..64 and
             is_number(span) and span >= 1.0e-12 and span <= 1.0e15 do
    preset = if quality == :draft, do: 1, else: 2
    validate(w * h <= div(2_097_152, preset))
    {blocks, _} = Enum.map_reduce(layers, {0, 0}, &layer/2)
    header = <<"ORT", 1, w::32, h::32, preset::32, threads::32>>
    dims = <<span::float-64, length(layers)::32>>

    {:ok,
     IO.iodata_to_binary([header, xyz(view), xyz(right), xyz(up), xyz(center), dims, blocks])}
  catch
    :invalid_scene -> {:error, :invalid_scene}
  end

  def encode(_, _, _, _), do: {:error, :invalid_scene}

  defp layer(%{vertices: vs, triangles: ts, color: {r, g, b}}, {v0, t0})
       when r in 0..255 and g in 0..255 and b in 0..255 and length(vs) > 0 and length(ts) > 0 do
    nv = length(vs)
    nt = length(ts)
    validate(nv >= 3 and nt > 0 and v0 + nv <= 500_000 and t0 + nt <= 500_000)
    vertices = for v <- vs, into: <<>>, do: xyz(v)
    triangles = for t <- ts, into: <<>>, do: triangle(t, nv)
    {[<<r, g, b, nv::32, nt::32>>, vertices, triangles], {v0 + nv, t0 + nt}}
  end

  defp layer(_, _), do: throw(:invalid_scene)

  defp xyz({x, y, z})
       when is_number(x) and is_number(y) and is_number(z) and abs(x) <= 1.0e15 and
              abs(y) <= 1.0e15 and abs(z) <= 1.0e15,
       do: <<x::float-64, y::float-64, z::float-64>>

  defp xyz(_), do: throw(:invalid_scene)

  defp triangle({i, j, k}, nv)
       when is_integer(i) and is_integer(j) and is_integer(k) and i >= 0 and j >= 0 and k >= 0 and
              i < nv and j < nv and k < nv,
       do: <<i::32, j::32, k::32>>

  defp triangle(_, _), do: throw(:invalid_scene)
  defp validate(true), do: :ok
  defp validate(false), do: throw(:invalid_scene)
end
