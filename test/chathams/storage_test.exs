defmodule Chathams.StorageTest do
  # Not async: each test swaps the global `Chathams.Storage` config.
  use ExUnit.Case, async: false

  alias Chathams.Storage

  @local_root Path.join(
                System.tmp_dir!(),
                "chathams-storage-test-#{System.unique_integer([:positive])}"
              )

  setup do
    original = Application.get_env(:chathams, Storage)
    on_exit(fn -> Application.put_env(:chathams, Storage, original) end)
    :ok
  end

  describe "the local adapter" do
    setup do
      Application.put_env(:chathams, Storage, adapter: Chathams.Storage.Local, root: @local_root)
      on_exit(fn -> File.rm_rf(@local_root) end)
      :ok
    end

    test "round-trips bytes and treats a missing key as not found" do
      key = "scans/1/pages/1.png"

      assert :ok = Storage.put(key, <<1, 2, 3>>)
      assert {:ok, <<1, 2, 3>>} = Storage.get(key)
      assert :ok = Storage.delete(key)
      assert {:error, :not_found} = Storage.get(key)
      assert :ok = Storage.delete(key)
    end

    test "replaces a file without writing into the old one" do
      key = "scans/1/pages/1.png"
      path = Path.join(@local_root, key)

      :ok = Storage.put(key, "old image")
      # A second name for the old file shows whether its own bytes were touched.
      kept = Path.join(@local_root, "kept.png")
      File.ln!(path, kept)

      assert :ok = Storage.put(key, "new image")
      assert {:ok, "new image"} = Storage.get(key)
      assert File.read!(kept) == "old image"
      assert File.ls!(Path.dirname(path)) == ["1.png"]
    end

    test "refuses a key that would escape the root" do
      assert {:error, :invalid_key} = Storage.put("../escape", "x")
      assert {:error, :invalid_key} = Storage.get("/etc/passwd")
    end
  end

  describe "the S3 adapter" do
    setup do
      store = start_supervised!({Agent, fn -> %{} end})

      Req.Test.stub(Chathams.Storage.StubS3, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)

        case conn.method do
          "PUT" ->
            Agent.update(store, &Map.put(&1, conn.request_path, body))
            Plug.Conn.resp(conn, 200, "")

          "GET" ->
            case Agent.get(store, &Map.fetch(&1, conn.request_path)) do
              {:ok, body} -> Plug.Conn.resp(conn, 200, body)
              :error -> Plug.Conn.resp(conn, 404, "")
            end

          "DELETE" ->
            Agent.update(store, &Map.delete(&1, conn.request_path))
            Plug.Conn.resp(conn, 204, "")
        end
      end)

      Application.put_env(:chathams, Storage,
        adapter: Chathams.Storage.S3,
        bucket: "chathams-scans",
        region: "eu-west-2",
        endpoint: "https://s3.example.test",
        access_key_id: "AKIDEXAMPLE",
        secret_access_key: "SECRET",
        req_options: [plug: {Req.Test, Chathams.Storage.StubS3}]
      )

      {:ok, store: store}
    end

    test "signs requests and round-trips bytes through the bucket", %{store: store} do
      key = "scans/7/scan.pdf"

      assert :ok = Storage.put(key, "%PDF on S3")
      assert {:ok, "%PDF on S3"} = Storage.get(key)
      assert Agent.get(store, &Map.keys/1) == ["/chathams-scans/scans/7/scan.pdf"]

      assert :ok = Storage.delete(key)
      assert {:error, :not_found} = Storage.get(key)
    end

    test "a non-2xx response is an error" do
      Req.Test.stub(Chathams.Storage.StubS3, fn conn -> Plug.Conn.resp(conn, 500, "") end)

      assert {:error, {:http_status, 500}} = Storage.get("scans/7/scan.pdf")
    end
  end
end
