defmodule OCEx.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    Task.Supervisor.start_link(name: OCEx.Raytrace.Supervisor, max_children: 2)
  end
end
