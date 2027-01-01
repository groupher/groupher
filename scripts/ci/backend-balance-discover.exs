# 只读取 Mix 项目配置和文件，不加载运行时配置、依赖、测试或数据库。
Mix.start()
api = List.first(System.argv()) || Path.expand("../../backend/api", __DIR__)

Mix.Project.in_project(:groupher_server, api, fn _ ->
  true = System.version() == "1.20.5"
  config = Mix.Project.config()
  paths = Keyword.fetch!(config, :test_paths)
  true = is_list(paths) and paths != [] and Enum.all?(paths, &is_binary/1)
  pattern = Keyword.get(config, :test_pattern, "*.{ex,exs}")
  true = is_binary(pattern)
  filters = Keyword.get(config, :test_load_filters, [&String.ends_with?(&1, "_test.exs")])
  true = is_list(filters) and filters != []

  # Mix1.20.5 无显式文件参数：先按 pattern 发现，再应用 load filters。
  # ignore filters 只区分非加载文件的 ignore/warn，不会否决已命中的 load filter。
  files =
    paths
    |> Enum.flat_map(fn root ->
      true = File.dir?(root)
      Path.wildcard(Path.join([root, "**", pattern]))
    end)
    |> Enum.uniq()
    |> Enum.filter(fn file ->
      Enum.any?(filters, fn
        %Regex{} = regex -> Regex.match?(regex, file)
        filter when is_function(filter, 1) -> filter.(file)
        _ -> raise "unsupported load filter"
      end)
    end)
    |> Enum.sort()

  true = files != []

  rows =
    Enum.map(files, fn file ->
      true = Path.type(file) == :relative and not String.contains?(file, ["..", "\\", "\n"])
      {:ok, %{type: :regular}} = File.lstat(file)
      %{file: file, sha256: Base.encode16(:crypto.hash(:sha256, File.read!(file)), case: :lower)}
    end)

  IO.puts("BACKEND_BALANCE_DISCOVERY " <> JSON.encode!(%{schema: 1, files: rows}))
end)
