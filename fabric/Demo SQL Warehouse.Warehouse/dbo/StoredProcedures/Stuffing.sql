create   proc Stuffing as 

insert [Demo Warehouse Table]
select top 50 Noise from [Demo Warehouse Table 2] order by ROW_NUMBER() OVER (order by NEWID())

insert [Demo Warehouse Table 2]
select top 50 Noise from [Demo Warehouse Table] order by ROW_NUMBER() OVER (order by NEWID())

GO