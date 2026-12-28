defmodule OCEx.Raytrace.Worker do
  @moduledoc false

  # A short-lived supervised owner keeps Port signals out of the caller's mailbox.
  def run(path, body, size, timeout) do
    owner = self()
    ref = make_ref()
    deadline = now() + timeout

    case Task.Supervisor.start_child(OCEx.Raytrace.Supervisor, fn ->
           monitor = Process.monitor(owner)
           result = execute(path, body, size, monitor, deadline)
           send(owner, {ref, result})
         end) do
      {:ok, pid} ->
        monitor = Process.monitor(pid)

        receive do
          {^ref, result} ->
            Process.demonitor(monitor, [:flush])
            result

          {:DOWN, ^monitor, _, _, _} ->
            {:error, :renderer_failed}
        end

      {:error, :max_children} ->
        {:error, :renderer_busy}

      {:error, _} ->
        {:error, :renderer_unavailable}
    end
  catch
    :exit, _ -> {:error, :renderer_unavailable}
  end

  defp execute(path, body, size, monitor, deadline) do
    Process.flag(:trap_exit, true)

    port =
      Port.open({:spawn_executable, path}, [:binary, :stream, :exit_status, :eof, :use_stdio])

    try do
      true = Port.command(port, [<<byte_size(body)::32>>, body])
      read(port, monitor, deadline, size, [], size + 32, false, nil)
    after
      if Port.info(port), do: Port.close(port)
    end
  rescue
    e in ErlangError ->
      if e.original in [:enoent, :eacces, :enoexec],
        do: {:error, :renderer_unavailable},
        else: {:error, :renderer_failed}

    ArgumentError ->
      {:error, :renderer_failed}
  end

  # Stream the response rather than trusting a native packet size. Require
  # both a complete, exact frame and a clean exit, in either order.
  defp read(_, _, _, size, chunks, 0, true, 0) do
    case IO.iodata_to_binary(Enum.reverse(chunks)) do
      <<"RGB", 1, ^size::32, build::64, trace::64, rss::64, rgb::binary>> ->
        {:ok, rgb, %{build_us: build, trace_us: trace, peak_bytes: rss}}

      _ ->
        {:error, :invalid_render_response}
    end
  end

  defp read(_, _, _, _, _, _, true, 0), do: {:error, :invalid_render_response}

  defp read(port, monitor, deadline, size, chunks, remaining, eof, status) do
    left = deadline - now()

    if left <= 0 do
      {:error, :render_timeout}
    else
      receive do
        {^port, {:data, bytes}} when byte_size(bytes) <= remaining ->
          read(
            port,
            monitor,
            deadline,
            size,
            [bytes | chunks],
            remaining - byte_size(bytes),
            eof,
            status
          )

        {^port, {:data, _}} ->
          {:error, :invalid_render_response}

        {^port, {:exit_status, 0}} ->
          read(port, monitor, deadline, size, chunks, remaining, eof, 0)

        {^port, {:exit_status, 2}} ->
          {:error, :invalid_scene}

        {^port, {:exit_status, _}} ->
          {:error, :renderer_failed}

        {^port, :eof} ->
          read(port, monitor, deadline, size, chunks, remaining, true, status)

        {:DOWN, ^monitor, _, _, _} ->
          {:error, :cancelled}

        {:EXIT, _, _} ->
          {:error, :renderer_failed}
      after
        left -> {:error, :render_timeout}
      end
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
