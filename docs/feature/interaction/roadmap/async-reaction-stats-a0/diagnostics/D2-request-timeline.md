# D2 请求时间线及连接占用

> 状态：已完成既有证据重算

详细采样共480个实际请求；正常窗口不启用该追踪。以下各阶段分别取请求分位数，不将阶段p95相加。完整区间、跨进程关系与样本见[evidence/request-timeline.json](evidence/request-timeline.json)。

## 测量口径

- 入队只覆盖本地Task与连接阶段，未启动网络监听；真实网络/代理排队为null。
- DBConnection.checkout/3返回至checkin/1调用按 PID 配对并裁剪到请求边界；wall_union 为墙钟并集，accumulated 为逐连接累计（重叠分别计算）。未配对记录使连接指标未知。原追踪未保存 checkout 返回值，无法单独验证失败返回的类型。
- SQL时间来自Ecto query_time，包含执行/传输/等待等；回调锚定区间是近似覆盖，连接持有中未覆盖部分含计算、调度、解码及追踪，不能全部叫CPU。
- 事务、资源定位、认证与结果构造按实际调用区间；并集计算避免嵌套重复。完整JSON编码包含Gate谓词构建，不能当作只做响应序列化。
- 同用户串行及48用户热点批次是详细归因，不等价30秒高并发正常吞吐。预构造客户端连接只移出测试签JWT/用户再读，仍执行真实服务端认证。

- SQL query_time 缺失语句数 0；连接未完整配对样本数 0。缺失时间不计作零。

## 分组阶段分位数

| 分组 | 并发 | 整请求checkout | 阶段 | 样本 | p50 ms | p95 ms | p99 ms |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | elapsed_us | 24 | 24.981208 | 38.856167 | 39.176792 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | other_and_unattributed_us | 24 | 1.941041 | 2.115792 | 2.7210010000000002 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | jason_all_encode_union_us | 24 | 1.611888 | 1.904952 | 2.2860489999999998 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | db_connection_wall_union_us | 24 | 17.734918 | 31.239749 | 31.811709 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | db_connection_accumulated_us | 24 | 17.734918 | 31.239749 | 31.811709 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | occupancy_outside_query_proxy_us | 24 | 4.427001000000001 | 8.503124 | 14.023249 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | ecto_query_time_wall_proxy_us | 24 | 11.769 | 27.787 | 28.965 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | ecto_query_time_sum_us | 24 | 11.769 | 27.787 | 28.965 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | authentication | 24 | 0.652208 | 1.063875 | 1.8099580000000002 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | client_connection_build | 24 | 0.0009170000000000001 | 0.00325 | 0.004125 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | front_desk | 24 | 6.775042 | 18.218833 | 20.659125 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | receipt_transaction | 24 | 8.432834000000001 | 21.095333 | 27.143625 |
| d12-timeline-g0sql-r1/original/prebuilt_client | 1 | False | result_build | 24 | 1.343667 | 2.97825 | 11.438417 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | elapsed_us | 24 | 27.514375 | 64.479125 | 286.984583 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | other_and_unattributed_us | 24 | 1.916333 | 2.126291 | 2.174208 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | jason_all_encode_union_us | 24 | 1.51542 | 4.405456 | 13.985798 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | db_connection_wall_union_us | 24 | 19.654251 | 52.978125999999996 | 279.46304200000003 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | db_connection_accumulated_us | 24 | 19.654251 | 52.978125999999996 | 279.46304200000003 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | occupancy_outside_query_proxy_us | 24 | 4.432626 | 6.741709 | 116.562875 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | ecto_query_time_wall_proxy_us | 24 | 17.173 | 48.152 | 164.693 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | ecto_query_time_sum_us | 24 | 17.173 | 48.152 | 164.693 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | authentication | 24 | 0.5920829999999999 | 1.4942090000000001 | 1.5919590000000001 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | client_connection_build | 24 | 0.475792 | 3.3100419999999997 | 4.648833 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | front_desk | 24 | 14.525459000000001 | 38.683625 | 46.240790999999994 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | receipt_transaction | 24 | 7.7267079999999995 | 16.306208 | 264.555375 |
| d12-timeline-g0sql-r1/original/regular | 1 | False | result_build | 24 | 1.520583 | 2.722791 | 5.603458 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | elapsed_us | 48 | 401.02658299999996 | 851.741125 | 1029.646458 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | other_and_unattributed_us | 48 | 3.2879180000000003 | 17.307249 | 19.872166 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | jason_all_encode_union_us | 48 | 2.120418 | 5.592547 | 6.570084 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | db_connection_wall_union_us | 48 | 328.215915 | 834.777916 | 989.902501 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | db_connection_accumulated_us | 48 | 328.215915 | 834.777916 | 989.902501 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | occupancy_outside_query_proxy_us | 48 | 20.765626 | 47.806083 | 90.100626 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | ecto_query_time_wall_proxy_us | 48 | 314.807 | 799.951 | 972.823 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | ecto_query_time_sum_us | 48 | 314.807 | 799.951 | 972.823 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | authentication | 48 | 5.435207999999999 | 47.964833 | 113.696917 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | client_connection_build | 48 | 1.553458 | 25.123708999999998 | 73.716916 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | front_desk | 48 | 42.763042 | 123.82291599999999 | 147.38479199999998 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | receipt_transaction | 48 | 282.651625 | 821.158875 | 970.971792 |
| d12-timeline-g0sql-r1/original/regular | 24 | False | result_build | 48 | 6.401416 | 96.307834 | 107.885791 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | elapsed_us | 24 | 49.969209 | 648.714375 | 1115.517041 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | other_and_unattributed_us | 24 | 2.1155839999999997 | 83.62275 | 189.66333300000002 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | jason_all_encode_union_us | 24 | 1.655808 | 3.467414 | 5.6079669999999995 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | db_connection_wall_union_us | 24 | 49.874209 | 648.132 | 1114.812208 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | db_connection_accumulated_us | 24 | 49.874209 | 648.132 | 1114.812208 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | occupancy_outside_query_proxy_us | 24 | 15.367833000000001 | 185.931541 | 276.266958 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | ecto_query_time_wall_proxy_us | 24 | 37.619 | 544.145 | 1060.71 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | ecto_query_time_sum_us | 24 | 37.619 | 544.145 | 1060.71 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | authentication | 24 | 0.594125 | 46.542208 | 68.466417 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | client_connection_build | 24 | 1.35175 | 63.718125 | 67.09875 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | front_desk | 24 | 23.186334 | 336.802125 | 404.561166 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | outer_checkout_region | 24 | 0.08604099999999999 | 0.576917 | 0.6848339999999999 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | receipt_transaction | 24 | 17.902583999999997 | 214.14520800000003 | 609.723875 |
| d12-timeline-g0sql-r1/original/regular | 1 | True | result_build | 24 | 2.577958 | 23.725292 | 83.439666 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | elapsed_us | 48 | 550.553375 | 1479.1147919999999 | 1529.376791 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | other_and_unattributed_us | 48 | 3.349333 | 16.283625 | 43.630249000000006 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | jason_all_encode_union_us | 48 | 2.106797 | 11.726037 | 85.494163 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | db_connection_wall_union_us | 48 | 422.541875 | 1469.1532080000002 | 1513.089416 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | db_connection_accumulated_us | 48 | 422.541875 | 1469.1532080000002 | 1513.089416 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | occupancy_outside_query_proxy_us | 48 | 54.983666 | 200.221875 | 251.618291 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | ecto_query_time_wall_proxy_us | 48 | 375.947 | 1386.42 | 1447.582 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | ecto_query_time_sum_us | 48 | 375.947 | 1386.42 | 1447.582 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | authentication | 48 | 10.044625 | 67.092375 | 168.152959 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | client_connection_build | 48 | 6.363791 | 61.578 | 62.087208 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | front_desk | 48 | 93.55675 | 167.451416 | 389.192958 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | outer_checkout_region | 48 | 67.7375 | 514.691875 | 613.893791 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | receipt_transaction | 48 | 258.011958 | 1209.3914169999998 | 1283.7262919999998 |
| d12-timeline-g0sql-r1/original/regular | 24 | True | result_build | 48 | 3.5329580000000003 | 57.664583 | 110.016042 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | elapsed_us | 24 | 21.168792 | 58.394083 | 294.37233299999997 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | other_and_unattributed_us | 24 | 1.816835 | 1.916667 | 2.059291 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | jason_all_encode_union_us | 24 | 1.43517 | 1.614153 | 1.990341 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | db_connection_wall_union_us | 24 | 14.239833 | 51.146415999999995 | 287.270375 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | db_connection_accumulated_us | 24 | 14.239833 | 51.146415999999995 | 287.270375 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | occupancy_outside_query_proxy_us | 24 | 3.357708 | 4.617584 | 79.62975 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | ecto_query_time_wall_proxy_us | 24 | 12.46 | 49.37 | 209.4 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | ecto_query_time_sum_us | 24 | 12.46 | 49.37 | 209.4 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | authentication | 24 | 0.522833 | 1.166 | 15.030375 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | client_connection_build | 24 | 0.000958 | 0.001125 | 0.001333 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | front_desk | 24 | 13.021334000000001 | 15.853958 | 35.397125 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | receipt_transaction | 24 | 4.112375 | 8.327416 | 275.11870799999997 |
| d12-timeline-g1-r1/fact_fused/prebuilt_client | 1 | False | result_build | 24 | 1.354708 | 1.602917 | 3.783125 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | elapsed_us | 24 | 22.513582999999997 | 134.96025 | 374.2645 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | other_and_unattributed_us | 24 | 1.736458 | 2.174376 | 2.306375 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | jason_all_encode_union_us | 24 | 1.708 | 1.994544 | 5.4802550000000005 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | db_connection_wall_union_us | 24 | 14.912377000000001 | 127.615334 | 190.82849900000002 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | db_connection_accumulated_us | 24 | 14.912377000000001 | 127.615334 | 190.82849900000002 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | occupancy_outside_query_proxy_us | 24 | 3.4870419999999998 | 6.027126 | 6.817043 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | ecto_query_time_wall_proxy_us | 24 | 13.21 | 125.613 | 186.719 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | ecto_query_time_sum_us | 24 | 13.21 | 125.613 | 186.719 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | authentication | 24 | 0.515334 | 0.790166 | 0.8955 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | client_connection_build | 24 | 0.46491699999999997 | 0.792917 | 2.5520419999999997 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | front_desk | 24 | 13.811708000000001 | 125.902791 | 358.091708 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | receipt_transaction | 24 | 4.571375 | 20.409041000000002 | 27.779042 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | False | result_build | 24 | 1.34225 | 6.421333 | 8.205125 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | elapsed_us | 48 | 91.422166 | 122.83933400000001 | 123.83270900000001 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | other_and_unattributed_us | 48 | 3.7353330000000002 | 7.696665 | 14.641333000000001 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | jason_all_encode_union_us | 48 | 2.548757 | 8.188759 | 10.467077 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | db_connection_wall_union_us | 48 | 58.158500999999994 | 100.389791 | 104.217333 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | db_connection_accumulated_us | 48 | 58.158500999999994 | 100.389791 | 104.217333 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | occupancy_outside_query_proxy_us | 48 | 17.978043000000003 | 44.189750999999994 | 50.810958 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | ecto_query_time_wall_proxy_us | 48 | 46.405 | 74.486 | 77.447 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | ecto_query_time_sum_us | 48 | 46.405 | 74.486 | 77.447 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | authentication | 48 | 9.341875 | 23.070625 | 29.496582999999998 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | client_connection_build | 48 | 3.2446669999999997 | 8.092832999999999 | 8.18075 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | front_desk | 48 | 30.887832999999997 | 49.222457999999996 | 61.948834000000005 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | receipt_transaction | 48 | 36.16625 | 80.32025 | 92.753041 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | False | result_build | 48 | 4.174167000000001 | 7.142667 | 40.776667 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | elapsed_us | 24 | 25.601125 | 35.681 | 293.86083299999996 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | other_and_unattributed_us | 24 | 1.82946 | 1.979624 | 2.160169 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | jason_all_encode_union_us | 24 | 1.638913 | 2.057621 | 2.10963 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | db_connection_wall_union_us | 24 | 25.514166 | 35.584375 | 293.76095799999996 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | db_connection_accumulated_us | 24 | 25.514166 | 35.584375 | 293.76095799999996 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | occupancy_outside_query_proxy_us | 24 | 9.360415999999999 | 11.201 | 45.551958 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | ecto_query_time_wall_proxy_us | 24 | 16.152 | 26.132 | 248.209 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | ecto_query_time_sum_us | 24 | 16.152 | 26.132 | 248.209 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | authentication | 24 | 0.437583 | 0.764042 | 0.975875 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | client_connection_build | 24 | 0.45775 | 4.114 | 10.385542 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | front_desk | 24 | 15.580458 | 19.188792000000003 | 21.054833 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | outer_checkout_region | 24 | 0.083 | 0.125791 | 0.137 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | receipt_transaction | 24 | 4.879667 | 6.388083 | 242.732875 |
| d12-timeline-g1-r1/fact_fused/regular | 1 | True | result_build | 24 | 1.794958 | 2.2475419999999997 | 33.027208 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | elapsed_us | 48 | 215.959416 | 468.45570799999996 | 486.65225 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | other_and_unattributed_us | 48 | 5.837791 | 18.488417000000002 | 38.105042999999995 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | jason_all_encode_union_us | 48 | 1.943751 | 12.198988 | 13.650036 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | db_connection_wall_union_us | 48 | 170.72220800000002 | 333.532667 | 337.748292 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | db_connection_accumulated_us | 48 | 170.72220800000002 | 333.532667 | 337.748292 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | occupancy_outside_query_proxy_us | 48 | 55.591667 | 157.677333 | 172.89666699999998 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | ecto_query_time_wall_proxy_us | 48 | 111.773 | 285.954 | 290.027 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | ecto_query_time_sum_us | 48 | 111.773 | 285.954 | 290.027 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | authentication | 48 | 8.399458000000001 | 29.123042 | 33.928459000000004 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | client_connection_build | 48 | 2.413208 | 15.445833 | 20.515792 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | front_desk | 48 | 62.585208 | 267.312 | 269.427792 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | outer_checkout_region | 48 | 0.9391670000000001 | 299.999625 | 317.25466700000004 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | receipt_transaction | 48 | 51.845875 | 255.41008300000001 | 268.923708 |
| d12-timeline-g1-r1/fact_fused/regular | 24 | True | result_build | 48 | 7.287542 | 28.356333 | 29.532334 |
| d12-timeline-g1-r1/original/regular | 1 | False | elapsed_us | 24 | 59.985791 | 360.392375 | 680.5694579999999 |
| d12-timeline-g1-r1/original/regular | 1 | False | other_and_unattributed_us | 24 | 1.959374 | 2.895708 | 132.339834 |
| d12-timeline-g1-r1/original/regular | 1 | False | jason_all_encode_union_us | 24 | 1.590027 | 2.480043 | 2.518575 |
| d12-timeline-g1-r1/original/regular | 1 | False | db_connection_wall_union_us | 24 | 48.666082 | 245.980546 | 661.1770409999999 |
| d12-timeline-g1-r1/original/regular | 1 | False | db_connection_accumulated_us | 24 | 48.95079 | 246.41225500000002 | 663.0397909999999 |
| d12-timeline-g1-r1/original/regular | 1 | False | occupancy_outside_query_proxy_us | 24 | 5.552416 | 36.037001 | 49.223413 |
| d12-timeline-g1-r1/original/regular | 1 | False | ecto_query_time_wall_proxy_us | 24 | 46.925333 | 244.108 | 632.853 |
| d12-timeline-g1-r1/original/regular | 1 | False | ecto_query_time_sum_us | 24 | 47.18 | 244.62 | 634.717 |
| d12-timeline-g1-r1/original/regular | 1 | False | authentication | 24 | 0.840292 | 20.33625 | 24.70725 |
| d12-timeline-g1-r1/original/regular | 1 | False | client_connection_build | 24 | 0.6102920000000001 | 4.090791 | 31.165708 |
| d12-timeline-g1-r1/original/regular | 1 | False | front_desk | 24 | 28.300166 | 171.668792 | 585.559792 |
| d12-timeline-g1-r1/original/regular | 1 | False | receipt_transaction | 24 | 10.925083 | 47.427375 | 52.2725 |
| d12-timeline-g1-r1/original/regular | 1 | False | result_build | 24 | 8.064042 | 47.432917 | 80.8415 |
| d12-timeline-g1-r1/original/regular | 24 | False | elapsed_us | 48 | 325.865458 | 491.151833 | 499.177792 |
| d12-timeline-g1-r1/original/regular | 24 | False | other_and_unattributed_us | 48 | 7.980417 | 145.017123 | 156.397 |
| d12-timeline-g1-r1/original/regular | 24 | False | jason_all_encode_union_us | 48 | 1.936279 | 4.1124920000000005 | 7.79879 |
| d12-timeline-g1-r1/original/regular | 24 | False | db_connection_wall_union_us | 48 | 169.092998 | 363.792625 | 375.362748 |
| d12-timeline-g1-r1/original/regular | 24 | False | db_connection_accumulated_us | 48 | 169.74178899999998 | 365.786542 | 376.65562300000005 |
| d12-timeline-g1-r1/original/regular | 24 | False | occupancy_outside_query_proxy_us | 48 | 25.026709999999998 | 44.567833 | 46.309289 |
| d12-timeline-g1-r1/original/regular | 24 | False | ecto_query_time_wall_proxy_us | 48 | 156.821 | 354.750209 | 368.126 |
| d12-timeline-g1-r1/original/regular | 24 | False | ecto_query_time_sum_us | 48 | 159.632 | 355.861 | 368.126 |
| d12-timeline-g1-r1/original/regular | 24 | False | authentication | 48 | 11.065875 | 151.524709 | 154.23433300000002 |
| d12-timeline-g1-r1/original/regular | 24 | False | client_connection_build | 48 | 2.2675 | 146.529583 | 149.031875 |
| d12-timeline-g1-r1/original/regular | 24 | False | front_desk | 48 | 149.092833 | 259.883042 | 269.106875 |
| d12-timeline-g1-r1/original/regular | 24 | False | receipt_transaction | 48 | 34.197083 | 62.95775 | 68.199625 |
| d12-timeline-g1-r1/original/regular | 24 | False | result_build | 48 | 38.184542 | 204.211042 | 210.702292 |
| d12-timeline-g1-r1/original/regular | 1 | True | elapsed_us | 24 | 25.460417 | 86.880584 | 404.9575 |
| d12-timeline-g1-r1/original/regular | 1 | True | other_and_unattributed_us | 24 | 1.92125 | 2.188918 | 2.197167 |
| d12-timeline-g1-r1/original/regular | 1 | True | jason_all_encode_union_us | 24 | 1.437292 | 1.6563599999999998 | 1.666377 |
| d12-timeline-g1-r1/original/regular | 1 | True | db_connection_wall_union_us | 24 | 25.379041 | 86.743459 | 404.867625 |
| d12-timeline-g1-r1/original/regular | 1 | True | db_connection_accumulated_us | 24 | 25.379041 | 86.743459 | 404.867625 |
| d12-timeline-g1-r1/original/regular | 1 | True | occupancy_outside_query_proxy_us | 24 | 11.180375 | 18.343334 | 54.091625 |
| d12-timeline-g1-r1/original/regular | 1 | True | ecto_query_time_wall_proxy_us | 24 | 14.329 | 74.803 | 350.776 |
| d12-timeline-g1-r1/original/regular | 1 | True | ecto_query_time_sum_us | 24 | 14.329 | 74.803 | 350.776 |
| d12-timeline-g1-r1/original/regular | 1 | True | authentication | 24 | 0.47008300000000003 | 3.468083 | 50.08475 |
| d12-timeline-g1-r1/original/regular | 1 | True | client_connection_build | 24 | 0.489416 | 27.935042000000003 | 198.970166 |
| d12-timeline-g1-r1/original/regular | 1 | True | front_desk | 24 | 13.74025 | 32.072792 | 37.638292 |
| d12-timeline-g1-r1/original/regular | 1 | True | outer_checkout_region | 24 | 0.076084 | 0.135792 | 0.283917 |
| d12-timeline-g1-r1/original/regular | 1 | True | receipt_transaction | 24 | 4.5635 | 48.051875 | 120.893 |
| d12-timeline-g1-r1/original/regular | 1 | True | result_build | 24 | 3.258375 | 13.252165999999999 | 27.985333999999998 |
| d12-timeline-g1-r1/original/regular | 24 | True | elapsed_us | 48 | 166.358125 | 507.581292 | 509.473167 |
| d12-timeline-g1-r1/original/regular | 24 | True | other_and_unattributed_us | 48 | 4.901332999999999 | 12.336043 | 16.541292000000002 |
| d12-timeline-g1-r1/original/regular | 24 | True | jason_all_encode_union_us | 48 | 2.0762869999999998 | 5.31446 | 8.66255 |
| d12-timeline-g1-r1/original/regular | 24 | True | db_connection_wall_union_us | 48 | 163.56004199999998 | 392.681 | 425.129375 |
| d12-timeline-g1-r1/original/regular | 24 | True | db_connection_accumulated_us | 48 | 163.56004199999998 | 392.681 | 425.129375 |
| d12-timeline-g1-r1/original/regular | 24 | True | occupancy_outside_query_proxy_us | 48 | 59.057790999999995 | 177.625459 | 200.596541 |
| d12-timeline-g1-r1/original/regular | 24 | True | ecto_query_time_wall_proxy_us | 48 | 101.839 | 271.155 | 296.907 |
| d12-timeline-g1-r1/original/regular | 24 | True | ecto_query_time_sum_us | 48 | 101.839 | 271.155 | 296.907 |
| d12-timeline-g1-r1/original/regular | 24 | True | authentication | 48 | 6.4954160000000005 | 17.533583999999998 | 19.807709 |
| d12-timeline-g1-r1/original/regular | 24 | True | client_connection_build | 48 | 2.707375 | 8.680665999999999 | 10.344292 |
| d12-timeline-g1-r1/original/regular | 24 | True | front_desk | 48 | 76.732208 | 340.404459 | 342.36283399999996 |
| d12-timeline-g1-r1/original/regular | 24 | True | outer_checkout_region | 48 | 0.48620800000000003 | 159.353792 | 160.009208 |
| d12-timeline-g1-r1/original/regular | 24 | True | receipt_transaction | 48 | 37.369292 | 57.248042 | 77.468583 |
| d12-timeline-g1-r1/original/regular | 24 | True | result_build | 48 | 23.827334 | 53.271375 | 283.819292 |

## 未归因及解释边界

各请求总区间减去已知主阶段并集后，仍保留other_and_unattributed，不将它补成某个猜测的CPU或GraphQL成本。normal窗口的VM CPU/GC属于另一数据源和范围，不与这些阶段直接相加。已采只读执行计划均在请求结束后执行，未混入以上延迟。

诊断工具干扰、完整语义候选及正常三轮结果见[最终诊断](comparison.md)和[正确性证据](evidence/candidate-correctness-verification.json)。
