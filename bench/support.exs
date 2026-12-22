defmodule ExSystolic.Bench.Support do
  @moduledoc false

  def env_metadata do
    {otp, _} = :erlang.system_info(:otp_release) |> to_string() |> Integer.parse()

    %{
      recorded_at: DateTime.utc_now() |> DateTime.to_iso8601(),
      elixir: System.version(),
      otp: otp,
      erts: :erlang.system_info(:version) |> to_string(),
      schedulers: System.schedulers_online(),
      system_architecture: :erlang.system_info(:system_architecture) |> to_string(),
      wordsize: :erlang.system_info({:wordsize, :external}),
      host: hostname(),
      ex_systolic: Application.spec(:ex_systolic, :vsn) |> to_string()
    }
  end

  def write_report!(path, metadata, body) do
    File.mkdir_p!(Path.dirname(path))

    contents = """
    # #{Path.basename(path, ".md")}

    Recorded at: #{metadata.recorded_at}

    ## Environment

    - Host: #{metadata.host}
    - Architecture: #{metadata.system_architecture}
    - Schedulers: #{metadata.schedulers}
    - Elixir: #{metadata.elixir}
    - OTP: #{metadata.otp} (ERTS #{metadata.erts})
    - ex_systolic: #{metadata.ex_systolic}

    #{body}
    """

    File.write!(path, contents)
  end

  defp hostname do
    case :inet.gethostname() do
      {:ok, name} -> to_string(name)
      _ -> "unknown"
    end
  end
end
