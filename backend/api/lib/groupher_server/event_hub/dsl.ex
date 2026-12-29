defmodule GroupherServer.EventHub.DSL do
  @moduledoc """
  事件和监听器的静态声明。应用装配负责登记执行责任。

      event / listen -> 编译检查 -> __event_hub__
  """

  defmacro __using__(options) do
    quote do
      import GroupherServer.EventHub.DSL, only: [event: 2, listen: 1]
      Module.register_attribute(__MODULE__, :hub_events, accumulate: true)
      Module.register_attribute(__MODULE__, :hub_listens, accumulate: true)
      @hub_options unquote(options)
      @before_compile GroupherServer.EventHub.DSL
    end
  end

  defmacro event(type, options) do
    quote do
      @hub_events GroupherServer.EventHub.DSL.declaration!(unquote(type), unquote(options))
    end
  end

  defmacro listen(types) do
    quote do
      if Enum.any?(Module.definitions_in(__MODULE__), fn {name, _} ->
           name in [
             :handle,
             :handle_batch,
             :handle_source_batch,
             :merge_key,
             :work_keys,
             :verify_handoff
           ]
         end) do
        raise ArgumentError, "listen must precede callbacks"
      end

      @hub_listens unquote(types)
    end
  end

  @doc false
  def declaration!(type, options) do
    validate!(name?(type), "invalid event type")

    validate!(
      Keyword.keyword?(options) and
        Keyword.keys(options) --
          [
            :required,
            :optional,
            :version,
            :identity,
            :compare,
            :validator,
            :require_suboperation,
            :retention
          ] ==
          [],
      "invalid event options"
    )

    validate!(Keyword.has_key?(options, :required), "missing required fields")
    required = Keyword.fetch!(options, :required)
    optional = Keyword.get(options, :optional, [])
    version = Keyword.get(options, :version, 1)
    validate!(is_integer(version) and version in 1..2_147_483_647, "invalid version")
    validate!(is_list(required) and is_list(optional), "invalid fields")
    names!(required ++ optional, "invalid or duplicate fields")

    fields = required ++ optional
    validate!(length(fields) <= 64, "too many fields")
    persistence = persistence!(options, required, fields)

    %{
      type: type,
      required: required,
      optional: optional,
      version: version,
      persistence: persistence
    }
  end

  defp persistence!(options, required, fields) do
    case Keyword.take(options, [
           :identity,
           :compare,
           :validator,
           :require_suboperation,
           :retention
         ]) do
      [] ->
        nil

      policy ->
        identity = policy[:identity]
        compare = policy[:compare]
        validator = policy[:validator]
        require_suboperation = Keyword.get(policy, :require_suboperation, false)
        retention = Keyword.get(policy, :retention, :retain)
        validate!(retention in [:retain, :managed], "invalid retention policy")

        validate!(
          is_list(identity) and identity != [] and is_list(compare),
          "invalid persistence fields"
        )

        names!(identity ++ compare, "duplicate persistence fields")

        validate!(
          identity -- required == [] and compare -- fields == [],
          "unknown persistence fields"
        )

        validate!(
          is_atom(validator) and validator not in [nil, true, false] and
            is_boolean(require_suboperation),
          "invalid persistence policy"
        )

        %{
          identity: identity,
          compare: compare,
          validator: validator,
          require_suboperation: require_suboperation,
          retention: retention
        }
    end
  end

  defmacro __before_compile__(env) do
    module = env.module
    events = Module.get_attribute(module, :hub_events) |> Enum.reverse()
    listens = Module.get_attribute(module, :hub_listens)
    options = Module.get_attribute(module, :hub_options)

    validate!(
      Keyword.keyword?(options) and Keyword.keys(options) -- [:key, :isolated, :test_only] == [],
      "invalid options"
    )

    validate!(events != [] or listens != [], "empty declaration")
    names!(Enum.map(events, & &1.type), "duplicate event")

    for %{persistence: %{validator: validator}} <- events do
      validate!(Module.defines?(module, {validator, 1}, :def), "missing payload validator")
    end

    test_only = Keyword.get(options, :test_only, false)
    validate!(is_boolean(test_only), "invalid test-only declaration")
    listener = listener!(module, listens, options)
    contract = %{module: module, events: events, listener: listener, test_only: test_only}

    validators =
      for %{type: type, persistence: %{validator: validator}} <- events do
        quote do
          def __event_hub_validate__(unquote(type), payload), do: unquote(validator)(payload)
        end
      end

    quote do
      @doc false
      unquote_splicing(validators)
      def __event_hub_validate__(_, _), do: false
      unquote(if listener, do: quote(do: @behaviour(GroupherServer.EventHub.Listener)))
      @doc "返回当前构建的声明。"
      def __event_hub__, do: unquote(Macro.escape(contract))
    end
  end

  defp listener!(module, listens, options) do
    callbacks =
      for {name, _} = signature <- Module.definitions_in(module),
          name in [
            :handle,
            :handle_batch,
            :handle_source_batch,
            :merge_key,
            :work_keys,
            :verify_handoff
          ],
          do: signature

    allowed = [
      handle: 2,
      handle_batch: 1,
      handle_source_batch: 1,
      merge_key: 1,
      work_keys: 1,
      verify_handoff: 2
    ]

    validate!(
      callbacks -- allowed == [] and Enum.all?(callbacks, &Module.defines?(module, &1, :def)),
      "invalid callback"
    )

    case listens do
      [] ->
        validate!(
          Keyword.drop(options, [:test_only]) == [] and callbacks == [],
          "publisher with key or callback"
        )

        nil

      [types] ->
        key = options[:key]
        validate!(name?(key), "missing or invalid key")
        validate!(is_list(types) and types != [], "invalid listen")
        names!(types, "invalid or duplicate listen")

        mode =
          case Keyword.take(callbacks, [:handle, :handle_batch, :handle_source_batch]) do
            [handle: 2] -> :each
            [handle_batch: 1] -> :batch
            [handle_source_batch: 1] -> :source_batch
            _ -> raise ArgumentError, "expected one handler"
          end

        validate!(
          mode != :source_batch or length(callbacks) == 1,
          "invalid source batch callbacks"
        )

        work = if :merge_key in Keyword.keys(callbacks), do: :progress, else: :work_item
        expanded = :work_keys in Keyword.keys(callbacks)
        validate!(not expanded or work == :work_item, "work_keys conflicts with merge_key")
        isolated = Keyword.get(options, :isolated, false)
        validate!(is_boolean(isolated), "invalid execution isolation")

        %{
          key: key,
          module: module,
          types: types,
          mode: mode,
          work: work,
          expanded: expanded,
          isolated: isolated
        }

      _ ->
        raise ArgumentError, "duplicate listen"
    end
  end

  defp names!(names, reason) do
    validate!(Enum.all?(names, &name?/1) and Enum.uniq(names) == names, reason)
  end

  defp name?(name) do
    is_atom(name) and name not in [nil, true, false] and byte_size(Atom.to_string(name)) <= 128 and
      Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, Atom.to_string(name))
  end

  defp validate!(true, _), do: {:ok, :valid}
  defp validate!(false, message), do: raise(ArgumentError, message)
end
