# Compare parsed calls with the review base so existing SQL can be removed incrementally.
defmodule RawSQLCheck do
  def calls(source) do
    tree = Code.string_to_quoted!(source)

    {_, aliases} =
      Macro.prewalk(tree, [:Repo, :SQL, :Postgrex], fn
        {:alias, _, [{:__aliases__, _, parts}, [as: {:__aliases__, _, [name]}]]} = node, names ->
          if List.last(parts) in names, do: {node, [name | names]}, else: {node, names}

        {:import, _, [{:__aliases__, _, parts} | options]} = node, names ->
          if List.last(parts) in names do
            opts = List.first(options) || []

            imports =
              for name <- [:query, :query!, :query_many, :query_many!],
                  arity <- 1..4,
                  opts[:only] in [nil, :functions] or
                    (is_list(opts[:only]) and {name, arity} in opts[:only]),
                  {name, arity} not in (opts[:except] || []),
                  do: {name, arity}

            {node, imports ++ names}
          else
            {node, names}
          end

        node, names ->
          {node, names}
      end)

    {_, calls} =
      Macro.prewalk(tree, [], fn node, found ->
        if forbidden?(node, aliases) do
          {node, [{Macro.to_string(node), elem(node, 1)[:line]} | found]}
        else
          {node, found}
        end
      end)

    Enum.reverse(calls)
  end

  defp forbidden?({{:., _, [{:__aliases__, _, parts}, fun]}, _, _}, aliases) do
    List.last(parts) in aliases and
      fun in [:query, :query!, :query_many, :query_many!]
  end

  defp forbidden?({:fragment, _, [sql | _]}, _aliases) when is_binary(sql) do
    Regex.match?(
      ~r/^\s*\(*\s*(SELECT|WITH|INSERT|UPDATE|DELETE|ALTER|CREATE|DROP|TRUNCATE)\b/i,
      sql
    )
  end

  defp forbidden?({name, _, args}, aliases) when is_atom(name) and is_list(args),
    do: {name, length(args)} in aliases

  defp forbidden?(_, _), do: false

  def git!(args) do
    case System.cmd("git", args) do
      {value, 0} -> value
      {_, status} -> raise "git failed (#{status})"
    end
  end

  def changed_files(base) do
    paths = ["--", "lib", "test"]

    changed =
      git!([
        "diff",
        "--relative",
        "--no-renames",
        "--diff-filter=AM",
        "--name-only",
        "-z",
        base | paths
      ])

    new = git!(["ls-files", "--others", "--exclude-standard", "-z" | paths])

    for path <- String.split(changed <> new, <<0>>, trim: true) |> Enum.uniq(),
        Path.extname(path) in [".ex", ".exs"],
        File.regular?(path) do
      path
    end
  end

  def run(base, files, root) do
    prefix = git!(["rev-parse", "--show-prefix"]) |> String.trim()

    for path <- files, reduce: [] do
      errors ->
        counts =
          Enum.reduce(List.wrap(base), %{}, fn revision, allowed ->
            old =
              case System.cmd("git", ["show", "#{revision}:#{prefix}#{path}"],
                     stderr_to_stdout: true
                   ) do
                {source, 0} -> calls(source)
                _ -> []
              end

            counts = Enum.frequencies_by(old, &elem(&1, 0))
            Map.merge(allowed, counts, fn _call, left, right -> max(left, right) end)
          end)

        current = calls(File.read!(Path.join(root, path)))

        {_, errors} =
          Enum.reduce(current, {counts, errors}, fn {call, line}, {left, acc} ->
            case Map.get(left, call, 0) do
              0 -> {left, ["#{path}:#{line}: use an Ecto query instead of raw SQL" | acc]}
              n -> {Map.put(left, call, n - 1), acc}
            end
          end)

        errors
    end
  end
end

errors =
  case System.argv() do
    ["--staged", snapshot | files] ->
      bases =
        case System.cmd("git", ["rev-parse", "--verify", "MERGE_HEAD^{commit}"],
               stderr_to_stdout: true
             ) do
          {commit, 0} -> ["HEAD", String.trim(commit)]
          _ -> ["HEAD"]
        end

      RawSQLCheck.run(bases, files, snapshot)

    [] ->
      base = System.get_env("RAW_SQL_BASE") || "HEAD"
      RawSQLCheck.run(base, RawSQLCheck.changed_files(base), ".")
  end

Enum.each(errors, &IO.puts(:stderr, &1))
if errors != [], do: System.halt(1)
