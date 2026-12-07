defmodule GroupherServer.CMS.Command.ConfirmationDefinition do
  @moduledoc """
  Supplies the strict JSON envelope shared by small domain Confirmation codecs.

      domain operation
        -> explicit Confirmation module
        -> string-key JSON envelope
        -> GroupherServer.CMS.Command.Receipt recovery

  The owning domain defines its payload keys and field types once; the macro
  generates `operations/0`, `encode/2`, and `decode/2` callbacks. Unsupported
  keys, types, variants, or schema versions fail closed at decode time.

  ## Examples

      defmodule ExampleConfirmation do
        use GroupherServer.CMS.Command.ConfirmationDefinition,
          operation: :example_update,
          data_keys: ["id"],
          field_types: %{"id" => :string}
      end
  """

  @doc """
  Installs the Receipt confirmation codec generated from one domain-owned payload schema.

  Required option: `:operation`. Optional options include `:operations`,
  `:data_keys`, `:field_types`, `:variant_key`, and schema version settings.
  `:transient_fields` 只声明首次执行可复用的内存字段；encode 不持久化它们，
  decode 后这些字段为 nil，领域 present 负责按原合同读取当前结果。
  """
  @spec __using__(keyword()) :: Macro.t()
  defmacro __using__(opts) do
    operation = Keyword.fetch!(opts, :operation)
    operations = Keyword.get(opts, :operations, [operation])
    data_keys = Keyword.get(opts, :data_keys)
    field_types = Keyword.get(opts, :field_types, %{})
    variant_key = Keyword.get(opts, :variant_key)
    schema_version = Keyword.get(opts, :schema_version, 1)
    supported_schema_versions = Keyword.get(opts, :supported_schema_versions, [schema_version])
    fields = ["schema_version", "operation", "data"]
    transient_fields = Keyword.get(opts, :transient_fields, [])

    quote do
      alias GroupherServer.CMS
      alias CMS.Command.Confirmation, as: Codec
      @behaviour CMS.Command.ConfirmationCodec
      @schema_version unquote(schema_version)
      @supported_schema_versions unquote(supported_schema_versions)
      @confirmation_fields unquote(fields)
      @operation unquote(operation)
      @operations unquote(operations)
      @data_keys unquote(data_keys)
      @field_types unquote(field_types)
      @variant_key unquote(variant_key)
      defstruct [:data] ++ unquote(transient_fields)

      if unquote(transient_fields) != [] do
        @impl true
        def execution_result(%__MODULE__{} = decoded, %__MODULE__{} = executed) do
          {:ok, Map.merge(decoded, Map.take(executed, unquote(transient_fields)))}
        end
      end

      @impl true
      def operations, do: @operations

      @impl true
      def encode(%__MODULE__{data: data}, operation)
          when operation in @operations and is_map(data) do
        payload = %{
          "schema_version" => @schema_version,
          "operation" => Codec.operation_tag(operation),
          "data" => data
        }

        if Codec.json_safe?(payload) and Codec.valid_data_keys?(data, @data_keys) and
             Codec.valid_data_schema?(data, @data_keys, @field_types) and
             Codec.valid_data_types?(data, @field_types) and
             Codec.valid_variant?(data, @variant_key, operation),
           do: {:ok, payload},
           else: {:error, :invalid_confirmation}
      end

      def encode(_value, _operation), do: {:error, :confirmation_mismatch}

      @impl true
      def decode(payload, operation) when operation in @operations and is_map(payload) do
        with {:ok, :pass} <- Codec.strict_keys(payload, @confirmation_fields),
             true <- payload["schema_version"] in @supported_schema_versions,
             true <- payload["operation"] == Codec.operation_tag(operation),
             data when is_map(data) <- payload["data"],
             true <- Codec.json_safe?(data),
             true <- Codec.valid_data_keys?(data, @data_keys),
             true <- Codec.valid_data_schema?(data, @data_keys, @field_types),
             true <- Codec.valid_data_types?(data, @field_types),
             true <- Codec.valid_variant?(data, @variant_key, operation) do
          {:ok, %__MODULE__{data: data}}
        else
          _ -> Codec.decode_error()
        end
      end

      def decode(_payload, _operation), do: Codec.decode_error()
    end
  end
end
