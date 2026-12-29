Code.require_file("test-response.exs", __DIR__)

rows =
  for mode <- [:retained, :consumed] do
    Task.async(fn ->
      samples =
        for index <- 1..1000, reduce: [] do
          samples ->
            conn = Plug.Test.conn(:get, "/") |> Plug.Conn.send_resp(200, "{}")
            if mode == :consumed, do: InteractionA0.TestResponse.consume(conn)
            {:message_queue_len, count} = Process.info(self(), :message_queue_len)

            if index in [1, 100, 1000],
              do: samples ++ [%{requests: index, mailbox_messages: count}],
              else: samples
        end

      %{mode: mode, samples: samples}
    end)
    |> Task.await(30_000)
  end

report = %{
  scope: "仅 Plug Test 适配器，不启动应用、不连接数据库，不将此测试耗时当成架构性能",
  rows: rows,
  note: "Plug.Test.sent_resp/1 会重新发送响应消息，不能用于回收。仅接收当前连接 ref 的响应；保留 sent 标记供下次 conn 自动清理。"
}

File.write!(
  System.fetch_env!("A0_RESPONSE_PROBE_REPORT"),
  Jason.encode!(report, pretty: true) <> "\n"
)

IO.inspect(rows)

[%{samples: retained}, %{samples: consumed}] = rows
true = List.last(retained).mailbox_messages == 1001
true = Enum.all?(consumed, &(&1.mailbox_messages == 1))
