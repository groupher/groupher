defmodule GroupherServer.Seed.LocalSchema do
  @moduledoc """
  Private development operations. The router mounts this schema only on the managed
  loopback endpoint. Every command also passes the database admission guard.
  """
  use Absinthe.Schema
  alias GroupherServer.LocalTestUsers

  scalar :seed_result do
    serialize(&Function.identity/1)
  end

  query do
    field :list_seed_users, :seed_result do
      arg(:run, non_null(:string))
      resolve(&execute("user.list", &1, &2))
    end

    field :preview_seed_cleanup, :seed_result do
      arg(:run, non_null(:string))
      resolve(&execute("cleanup.run", &1, &2))
    end

    field :seed_operation_result, :seed_result do
      arg(:run, non_null(:string))
      arg(:alias, non_null(:string))
      arg(:command_id, non_null(:id))

      resolve(fn args, _ ->
        command("sdk.result", %{
          "run" => args.run,
          "alias" => args.alias,
          "commandId" => args.command_id
        })
      end)
    end
  end

  mutation do
    field :prepare_seed_monitor, :seed_result do
      arg(:run, non_null(:string))
      arg(:alias, non_null(:string))
      arg(:community, non_null(:string))
      resolve(&execute("case.monitor-v3", &1, &2))
    end

    field :create_seed_user, :seed_result do
      arg(:run, non_null(:string))
      arg(:alias, non_null(:string))
      resolve(&execute("user.create", &1, &2))
    end

    field :login_seed_user, :seed_result do
      arg(:run, non_null(:string))
      arg(:alias, non_null(:string))
      arg(:community, :string)

      resolve(fn args, _ ->
        app = if args[:community], do: "community", else: "token"

        with {:ok, session} <- command("user.login", Map.put(strings(args), "app", app)) do
          {:ok, Map.take(session, [:login, :accessToken, :accessExpiresAt])}
        end
      end)
    end

    field :observe_seed_home, :seed_result do
      resolve(fn _, _ -> command("home.observe", %{"run" => "home"}) end)
    end

    field :prepare_seed_home, :seed_result do
      resolve(fn _, _ -> command("home.prepare", %{"run" => "home"}) end)
    end

    field :grant_seed_community_lord, :seed_result do
      arg(:run, non_null(:string))
      arg(:alias, non_null(:string))
      arg(:community, non_null(:string))

      resolve(fn args, _ ->
        command("user.grant", Map.put(strings(args), "role", "lord"))
      end)
    end

    field :grant_seed_global_permissions, :seed_result do
      arg(:run, non_null(:string))
      arg(:alias, non_null(:string))
      arg(:permissions, non_null(list_of(non_null(:string))))

      resolve(fn args, _ ->
        permissions = Map.new(args.permissions, &{&1, true})

        command("user.grant", %{
          "run" => args.run,
          "alias" => args.alias,
          "scope" => "global",
          "permissions" => permissions
        })
      end)
    end

    field :apply_seed_cleanup, :seed_result do
      arg(:run, non_null(:string))
      arg(:retain_unconfirmed, :string)
      arg(:reason, :string)

      resolve(fn args, _ ->
        params = args |> strings() |> Map.put("apply", true)

        params =
          if args[:retain_unconfirmed],
            do: Map.put(params, "retain-unconfirmed", args.retain_unconfirmed),
            else: params

        command("cleanup.run", params)
      end)
    end

    # The payload contains local resource aliases and operation-specific retry metadata.
    # Each field dispatches one fixed bookkeeping command; callers cannot select a handler.
    field :prepare_seed_operation, :seed_result do
      arg(:run, non_null(:string))
      arg(:input, non_null(:string))
      resolve(&metadata("sdk.prepare", &1, &2))
    end

    field :prepare_seed_article, :seed_result do
      arg(:run, non_null(:string))
      arg(:input, non_null(:string))
      resolve(&metadata("article.prepare", &1, &2))
    end

    field :begin_seed_article, :seed_result do
      arg(:run, non_null(:string))
      arg(:input, non_null(:string))
      resolve(&metadata("article.begin", &1, &2))
    end

    field :record_seed_article, :seed_result do
      arg(:run, non_null(:string))
      arg(:input, non_null(:string))
      resolve(&metadata("article.record", &1, &2))
    end

    field :prepare_seed_comment, :seed_result do
      arg(:run, non_null(:string))
      arg(:input, non_null(:string))
      resolve(&metadata("comment.prepare", &1, &2))
    end

    field :record_seed_comment, :seed_result do
      arg(:run, non_null(:string))
      arg(:input, non_null(:string))
      resolve(&metadata("comment.record", &1, &2))
    end
  end

  defp metadata(name, %{run: run, input: json}, _) do
    case Jason.decode(json) do
      {:ok, args} when is_map(args) -> command(name, Map.put(args, "run", run))
      _ -> {:error, "Invalid seed operation input."}
    end
  end

  defp strings(args), do: Map.new(args, fn {k, v} -> {Atom.to_string(k), v} end)
  defp execute(name, args, _), do: command(name, strings(args))

  defp command(name, args) do
    case LocalTestUsers.execute(Map.put(args, "command", name)) do
      {:ok, result} ->
        {:ok, result}

      {:error, {:slug_retained, state}} ->
        {:error,
         %{
           message: "slug_retained",
           extensions: %{
             code: "slug_retained",
             slug: args["slug"],
             lifecycle: state,
             action: "choose_a_new_slug"
           }
         }}

      {:error, %{reason: reason}} when is_atom(reason) ->
        {:error, Atom.to_string(reason)}

      {:error, reason} when is_atom(reason) ->
        {:error, Atom.to_string(reason)}

      _ ->
        {:error, "local_test_command_failed"}
    end
  end
end
