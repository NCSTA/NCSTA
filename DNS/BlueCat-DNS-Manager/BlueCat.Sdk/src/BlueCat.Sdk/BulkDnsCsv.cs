using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text;

namespace BlueCat.Sdk;

/// <summary>Prepare the documented native BAM CSV format for offline review. Does not submit changes.</summary>
public static class BulkDnsCsv
{
    private static readonly HashSet<string> Supported = new(StringComparer.OrdinalIgnoreCase)
    { "A", "AAAA", "CNAME", "MX", "SRV", "TXT", "HINFO", "NAPTR", "CAA", "CERT", "DHCID", "DNAME", "DS", "NS", "PTR", "SSHFP", "TLSA" };
    public static string Export(IEnumerable<BulkDnsRow> rows)
    {
        ArgumentNullException.ThrowIfNull(rows);
        StringBuilder csv = new();
        foreach (var row in rows)
        {
            if (!Enum.IsDefined(row.Action)) throw new ArgumentException("Invalid action.");
            if (row.Fqdn.Length < 2 || !row.Fqdn.EndsWith('.') || row.Fqdn.Any(char.IsWhiteSpace))
                throw new ArgumentException("Use an absolute name ending in a dot to avoid zone ambiguity.");
            if (row.Ttl is < 0 or > 2147483647) throw new ArgumentException("Invalid TTL.");
            if (!Supported.Contains(row.RecordType) || string.IsNullOrWhiteSpace(row.RData))
                throw new ArgumentException("Unsupported record type or empty RDATA.");
            if (row.RData == "*") throw new ArgumentException("Wildcard deletion is intentionally not supported.");
            var type = row.RecordType.ToUpperInvariant();
            if ((type is "A" or "AAAA") &&
                (!IPAddress.TryParse(row.RData, out var ip) ||
                 ip.AddressFamily != (type == "A" ? AddressFamily.InterNetwork : AddressFamily.InterNetworkV6)))
                throw new ArgumentException("Incorrect address family.");
            if (type is "MX" or "SRV")
            {
                var parts = row.RData.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                var count = type == "MX" ? 1 : 3;
                if (parts.Length != count + 1 || parts.Take(count).Any(p => !ushort.TryParse(p, NumberStyles.None, CultureInfo.InvariantCulture, out _)))
                    throw new ArgumentException("Invalid MX/SRV data.");
            }
            csv.AppendJoin(",", new[] { row.Action.ToString().ToLowerInvariant(), row.Fqdn,
                row.Ttl?.ToString(CultureInfo.InvariantCulture) ?? "", type, row.RData, row.Comment }.Select(Quote));
            csv.Append("\r\n");
        }
        return csv.ToString();
    }
    private static string Quote(string field)
    {
        if (field.Any(char.IsControl)) throw new ArgumentException("Control characters are not allowed in CSV fields.");
        return field.Contains(',') || field.Contains('"') ? "\"" + field.Replace("\"", "\"\"") + "\"" : field;
    }
}
