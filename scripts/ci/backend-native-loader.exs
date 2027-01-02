defmodule GroupherCI.NativeLoader do
  @moduledoc false

  def trace(:stop, env) do
    context = :persistent_term.get({__MODULE__, :context})
    file = Path.relative_to(env.file, context.api)

    if MapSet.member?(context.files, file) do
      File.write!(context.output, [JSON.encode!(%{file: file, event: "loaded"}), "\n"], [:append])
    end

    :ok
  end

  def trace(_, _), do: :ok
end

:persistent_term.put({GroupherCI.NativeLoader, :context}, %{
  api: System.fetch_env!("TESTGRAPH_API"),
  files: System.fetch_env!("BACKEND_REQUESTED_FILES") |> JSON.decode!() |> MapSet.new(),
  output: System.fetch_env!("BACKEND_LOADED_EVENTS")
})

Code.put_compiler_option(:tracers, [GroupherCI.NativeLoader | Code.get_compiler_option(:tracers)])
