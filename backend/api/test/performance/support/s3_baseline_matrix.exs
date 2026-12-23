# Reproduce the additional Scenario matrices against the fixed S3.0 modules.
# Explicitly pass this file to mix test in its own VM.
Code.require_file("s3_revision.exs", __DIR__)
System.put_env("INTERACTION_S3_REVISION", "baseline")
revision = GroupherServer.Performance.S3Revision.load!()
IO.puts("Interaction S3 matrix revision #{revision.sha}")

if path = System.get_env("INTERACTION_S3_REVISION_REPORT") do
  File.write!(path, Jason.encode!(revision, pretty: true) <> "\n")
end

Code.require_file("../interaction_s3/entries_test.exs", __DIR__)
Code.require_file("../comments/emotions_test.exs", __DIR__)
