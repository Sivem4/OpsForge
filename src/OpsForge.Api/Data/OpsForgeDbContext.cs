using Microsoft.EntityFrameworkCore;
using OpsForge.Api.Incidents;

namespace OpsForge.Api.Data;

public sealed class OpsForgeDbContext(DbContextOptions<OpsForgeDbContext> options) : DbContext(options)
{
    public DbSet<Incident> Incidents => Set<Incident>();

    protected override void OnModelCreating(ModelBuilder modelBuilder)
    {
        var incidents = modelBuilder.Entity<Incident>();
        incidents.ToTable("Incidents", table =>
        {
            table.HasCheckConstraint("CK_Incidents_Title_NotBlank", "LEN([Title]) > 0");
            table.HasCheckConstraint("CK_Incidents_Status", "[Status] IN (1, 2, 3)");
            table.HasCheckConstraint("CK_Incidents_Timestamps_Utc",
                "DATEPART(TZOFFSET, [CreatedAtUtc]) = 0 AND DATEPART(TZOFFSET, [UpdatedAtUtc]) = 0");
            table.HasCheckConstraint("CK_Incidents_Timestamps_Order", "[UpdatedAtUtc] >= [CreatedAtUtc]");
        });

        incidents.HasKey(incident => incident.Id);
        incidents.Property(incident => incident.Id).UseIdentityColumn();
        incidents.Property(incident => incident.Title).IsRequired().HasMaxLength(Incident.TitleMaxLength);
        incidents.Property(incident => incident.Description).HasMaxLength(Incident.DescriptionMaxLength);
        incidents.Property(incident => incident.Status).HasConversion<byte>().HasColumnType("tinyint");
        incidents.Property(incident => incident.CreatedAtUtc).HasPrecision(7);
        incidents.Property(incident => incident.UpdatedAtUtc).HasPrecision(7);
    }
}
