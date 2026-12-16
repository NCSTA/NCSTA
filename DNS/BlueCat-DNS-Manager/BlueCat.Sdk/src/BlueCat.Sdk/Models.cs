using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace BlueCat.Sdk;

public sealed record Resource(
    [property: JsonPropertyName("id")] long Id,
    [property: JsonPropertyName("type")] string? Type,
    [property: JsonPropertyName("name")] string? Name,
    [property: JsonPropertyName("absoluteName")] string? AbsoluteName,
    [property: JsonPropertyName("ttl")] long? Ttl)
{
    [JsonExtensionData] public Dictionary<string, JsonElement>? AdditionalData { get; init; }
}

public enum DnsKind { A, AAAA, CNAME, MX, TXT, SRV, Generic }
public enum AddressScope { Configuration, Block, Network }
public enum DeploymentScope { Specific, Related }
public enum BulkAction { Add, Update, Delete }

public sealed record LinkedRecord(long Id, string Type);

/// <summary>Validated input; not a mirror of every BAM response field.</summary>
public sealed record DnsRecordInput(
    DnsKind Kind, string Name, string Value, long Ttl = 300,
    bool ReverseRecord = false, LinkedRecord? Target = null)
{
    internal string ApiType => Kind switch
    {
        DnsKind.A or DnsKind.AAAA => "HostRecord",
        DnsKind.CNAME => "AliasRecord",
        DnsKind.MX => "MXRecord", DnsKind.TXT => "TXTRecord",
        DnsKind.SRV => "SRVRecord", DnsKind.Generic => "GenericRecord",
        _ => throw new ArgumentOutOfRangeException(nameof(Kind))
    };

    internal Dictionary<string, object> Payload(bool update = false)
    {
        if (Ttl is < 0 or > 2147483647) throw new ArgumentOutOfRangeException(nameof(Ttl));
        if (string.IsNullOrWhiteSpace(Name) || Name.Any(char.IsControl) || Name.Any(char.IsWhiteSpace))
            throw new ArgumentException("A valid relative record name is required.");
        if (string.IsNullOrWhiteSpace(Value)) throw new ArgumentException("Record data is required.");
        if (Name.EndsWith('.')) throw new ArgumentException("Use a relative name in the selected zone.");
        if (ReverseRecord && Kind is not (DnsKind.A or DnsKind.AAAA))
            throw new ArgumentException("PTR creation applies only to host records.");
        var p = new Dictionary<string, object> { ["type"] = ApiType, ["name"] = Name, ["ttl"] = Ttl };
        var parts = Value.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        switch (Kind)
        {
            case DnsKind.A:
            case DnsKind.AAAA:
                if (!IPAddress.TryParse(Value, out var ip) ||
                    ip.AddressFamily != (Kind == DnsKind.A ? AddressFamily.InterNetwork : AddressFamily.InterNetworkV6))
                    throw new ArgumentException("Address family does not match record type.");
                p["addresses"] = new[] { new { type = Kind == DnsKind.A ? "IPv4Address" : "IPv6Address", address = ip.ToString() } };
                if (update) p["reverseRecord"] = ReverseRecord;
                break;
            case DnsKind.CNAME:
                if (Target is null || Target.Id <= 0 || string.IsNullOrWhiteSpace(Target.Type))
                    throw new ArgumentException("Select an existing BAM target record.");
                p["linkedRecord"] = new { id = Target.Id, type = Target.Type };
                break;
            case DnsKind.MX:
                if (parts.Length != 2) throw new ArgumentException("MX requires priority and target.");
                p["priority"] = U16(parts[0]); p["linkedRecord"] = new { absoluteName = parts[1] };
                break;
            case DnsKind.SRV:
                if (parts.Length != 4) throw new ArgumentException("SRV requires priority, weight, port and target.");
                p["priority"] = U16(parts[0]); p["weight"] = U16(parts[1]); p["port"] = U16(parts[2]);
                p["linkedRecord"] = new { absoluteName = parts[3] }; break;
            case DnsKind.TXT: p["text"] = Value; break;
            case DnsKind.Generic: p["rdata"] = Value; break;
            default: throw new ArgumentOutOfRangeException(nameof(Kind));
        }
        return p;
    }
    static ushort U16(string s) => ushort.TryParse(s, NumberStyles.None, CultureInfo.InvariantCulture, out var n)
        ? n : throw new ArgumentException("DNS numeric fields must be between 0 and 65535.");
}

public sealed class BlueCatApiException : Exception
{
    public HttpStatusCode StatusCode { get; }
    public string Method { get; }
    public string RequestPath { get; }
    internal BlueCatApiException(HttpStatusCode status, string method, string path)
        : base($"BAM returned HTTP {(int)status} ({status}) for {method} {path}.")
        => (StatusCode, Method, RequestPath) = (status, method, path);
}

public sealed record BulkDnsRow(BulkAction Action, string Fqdn, long? Ttl, string RecordType, string RData, string Comment = "");
