defmodule Chathams.RuntimeConfigTest do
  use ExUnit.Case, async: false

  alias Chathams.RuntimeConfig

  describe "mailer_options/1" do
    test "SMTP without a username leaves the credentials out and does not authenticate" do
      options = RuntimeConfig.mailer_options(%{"SMTP_RELAY" => "smtp.example.com"})

      assert options[:adapter] == Swoosh.Adapters.SMTP
      assert options[:relay] == "smtp.example.com"
      assert options[:port] == 587
      assert options[:ssl] == false
      assert options[:tls] == :if_available
      assert options[:auth] == :never
      refute Keyword.has_key?(options, :username)
      refute Keyword.has_key?(options, :password)
      refute Keyword.has_key?(options, :sockopts)
    end

    test "SMTP with a username sends the credentials and authenticates" do
      options =
        RuntimeConfig.mailer_options(%{
          "SMTP_RELAY" => "smtp.example.com",
          "SMTP_USERNAME" => "chathams",
          "SMTP_PASSWORD" => "secret"
        })

      assert options[:username] == "chathams"
      assert options[:password] == "secret"
      assert options[:auth] == :always
    end

    test "STARTTLS verifies the relay certificate and host name" do
      options = RuntimeConfig.mailer_options(%{"SMTP_RELAY" => "smtp.example.com"})
      tls = options[:tls_options]

      assert tls[:verify] == :verify_peer
      assert is_list(tls[:cacerts]) and tls[:cacerts] != []
      assert tls[:server_name_indication] == ~c"smtp.example.com"
      assert tls[:customize_hostname_check][:match_fun]
    end

    test "SMTP_SSL uses implicit TLS on port 465 with the same TLS options" do
      options =
        RuntimeConfig.mailer_options(%{"SMTP_RELAY" => "smtp.example.com", "SMTP_SSL" => "true"})

      assert options[:ssl] == true
      assert options[:port] == 465
      assert options[:sockopts] == options[:tls_options]
    end

    test "refuses the local adapter, which stores mail in memory and sends nothing" do
      assert_raise RuntimeError, ~r/MAIL_ADAPTER=local/, fn ->
        RuntimeConfig.mailer_options(%{"MAIL_ADAPTER" => "local"})
      end
    end
  end

  describe "cron_time_zone/2" do
    test "keeps other plugins such as Lifeline when setting the Cron time zone" do
      plugins = [
        {Oban.Plugins.Lifeline, rescue_after: {2, :hours}},
        {Oban.Plugins.Cron, crontab: [{"0 8 * * *", Chathams.Reminders.Worker}]}
      ]

      updated = RuntimeConfig.cron_time_zone(plugins, "Pacific/Auckland")

      assert {Oban.Plugins.Lifeline, [rescue_after: {2, :hours}]} in updated

      conf = Oban.Config.new(repo: Chathams.Repo, queues: [], plugins: updated)

      assert {Oban.Lifeline, [rescue_after: {2, :hours}]} in conf.plugins
    end

    test "the application's own Oban config has Lifeline for interrupted reads" do
      config = Config.Reader.read!(Path.expand("../../config/config.exs", __DIR__), env: :prod)

      plugins =
        config
        |> Keyword.fetch!(:chathams)
        |> Keyword.fetch!(Oban)
        |> Keyword.fetch!(:plugins)

      assert {Oban.Plugins.Lifeline, [rescue_after: {2, :hours}]} in plugins

      updated = RuntimeConfig.cron_time_zone(plugins, "Pacific/Auckland")
      conf = Oban.Config.new(repo: Chathams.Repo, queues: [], plugins: updated)

      assert {Oban.Lifeline, [rescue_after: {2, :hours}]} in conf.plugins
    end

    test "schedules the Cron plugin in the given time zone" do
      plugins = [
        {Oban.Plugins.Cron, crontab: [{"0 8 * * *", Chathams.Reminders.Worker}]}
      ]

      assert [{Oban.Plugins.Cron, plugin_options}] =
               RuntimeConfig.cron_time_zone(plugins, "Pacific/Auckland")

      assert plugin_options[:timezone] == "Pacific/Auckland"

      conf =
        Oban.Config.new(
          repo: Chathams.Repo,
          queues: [],
          plugins: RuntimeConfig.cron_time_zone(plugins, "Pacific/Auckland")
        )

      assert [{Oban.Cron, cron_options}] = conf.plugins
      assert cron_options[:timezone] == "Pacific/Auckland"

      pid = start_supervised!({Oban.Cron, [conf: conf] ++ cron_options})
      state = :sys.get_state(pid)

      assert state.timezone == "Pacific/Auckland"

      assert Enum.all?(state.crontab, fn {_expr, _parsed, _worker, _options, zone} ->
               zone == "Pacific/Auckland"
             end)
    end
  end
end
