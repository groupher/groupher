Mix.start()
Mix.env(:test)

Mix.Project.in_project(:groupher_server, "backend/api", fn _ ->
  config = Mix.Project.config()
  paths = Keyword.fetch!(config, :test_paths)
  pattern = Keyword.get(config, :test_pattern, "*.{ex,exs}")
  filters = Keyword.fetch!(config, :test_load_filters)

  files =
    paths
    |> Mix.Utils.extract_files(pattern)
    |> Enum.filter(fn file ->
      Enum.any?(filters, fn
        filter when is_function(filter, 1) -> filter.(file)
        %Regex{} = filter -> Regex.match?(filter, file)
        filter when is_binary(filter) -> filter == file
      end)
    end)
    |> Enum.sort()

  helpers = Enum.map(paths, &Path.join(&1, "test_helper.exs"))
  true = Enum.all?(helpers, &File.regular?/1)
  IO.puts(JSON.encode!(%{files: files, helpers: helpers}))
end)
