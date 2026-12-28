defmodule OCEx.Raytrace do
  @moduledoc """
  Bounded, CPU-only orthographic rendering of colored triangle meshes.

  Each call starts a supervised executable separate from the VM. A third
  simultaneous job returns `:renderer_busy`. No display or GPU is required.
  The helper works in camera-span units. A virtual floor below minimum Z
  receives shadows in views looking down. Visibility samples, shadow bias
  and ambient occlusion distances scale with the mesh bounds.
  """
  alias OCEx.Raytrace.{Frame, Worker}
  @type xyz :: {number(), number(), number()}
  @type camera :: %{
          width: pos_integer(),
          height: pos_integer(),
          view: xyz(),
          right: xyz(),
          up: xyz(),
          center: xyz(),
          span: number()
        }
  @type layer :: %{
          vertices: [xyz()],
          triangles: [{non_neg_integer(), non_neg_integer(), non_neg_integer()}],
          color: {byte(), byte(), byte()}
        }

  @doc """
  Returns row-major RGB8 pixels starting at the top left.

  Supply a world-space camera center, positive horizontal span and an
  orthonormal frame. Right crossed with up points toward the viewer
  (`:view`). Layers have sRGB colors and zero-based vertex indices.
  The helper shades in linear light. Degenerate facets are skipped,
  and every layer must contain a nondegenerate triangle. Avoid overlapping
  coplanar surfaces of different colors since their depth order is ambiguous.

  Options are `:quality` (`:draft` or `:final`), `:threads` (1–8, defaults
  to at most eight online schedulers) and `:timeout` (1–120000 ms, default
  60000 for the native job). Validation and packing happen before
  admission to the two-worker pool and are outside the timeout.
  Draft uses one primary and six light samples,
  final uses four primary samples with sixteen light samples each.
  Dimensions are 1–2048, with at most 2097152 draft or 1048576 final
  pixels. Limits per job are 64 layers, 500000 vertices and 500000
  triangles. Coordinates and span have magnitude at most 1e15, span at
  least 1e-12, and vertices must be within 1e9 spans of the camera center.

  Errors include `:invalid_scene`, `:invalid_options`, `:renderer_busy`,
  `:renderer_unavailable`, `:renderer_failed`, `:invalid_render_response`
  and `:render_timeout`. To cancel, terminate the task making the call.
  """
  @spec render(camera(), [layer()], keyword()) :: {:ok, binary()} | {:error, atom()}
  def render(camera, layers, opts \\ []) do
    with {:ok, rgb, _} <- profile(camera, layers, opts), do: {:ok, rgb}
  end

  @doc """
  Like `render/3`, with timing and size information for benchmarks.

  Returns `{:ok, pixels, metrics}` on success. Times are in microseconds.
  `:wall_us` includes the worker round trip, including `:build_us` (native scene
  decode and construction) and `:trace_us`, and excludes `:pack_us`. The helper
  reports its own peak resident size in `:peak_bytes` (zero if unavailable).
  """
  @spec profile(camera(), [layer()], keyword()) :: {:ok, binary(), map()} | {:error, atom()}
  def profile(camera, layers, opts) do
    with {:ok, quality, threads, timeout} <- options(opts),
         {pack_us, {:ok, body}} <-
           :timer.tc(fn -> Frame.encode(camera, layers, quality, threads) end),
         exe = Application.app_dir(:ocex, "priv/ocex_raytrace"),
         {wall_us, {:ok, rgb, stats}} <-
           :timer.tc(fn -> Worker.run(exe, body, camera.width * camera.height * 3, timeout) end) do
      {:ok, rgb,
       Map.merge(stats, %{
         pack_us: pack_us,
         wall_us: wall_us,
         request_bytes: byte_size(body) + 4,
         threads: threads
       })}
    else
      {_, {:error, _} = error} -> error
      error -> error
    end
  end

  defp options(opts) do
    if Keyword.keyword?(opts) and Keyword.keys(opts) -- [:quality, :timeout, :threads] == [] do
      quality = Keyword.get(opts, :quality, :draft)
      timeout = Keyword.get(opts, :timeout, 60_000)
      threads = Keyword.get(opts, :threads, min(System.schedulers_online(), 8))

      if quality in [:draft, :final] and threads in 1..8 and timeout in 1..120_000,
        do: {:ok, quality, threads, timeout},
        else: {:error, :invalid_options}
    else
      {:error, :invalid_options}
    end
  end
end
