CREATE TABLE [dbo].[Demo Warehouse Table 2] (
    [ID]    BIGINT       IDENTITY NOT NULL,
    [Noise] VARCHAR (50) NOT NULL
);


GO

ALTER TABLE [dbo].[Demo Warehouse Table 2]
    ADD PRIMARY KEY NONCLUSTERED ([ID] ASC) NOT ENFORCED;


GO