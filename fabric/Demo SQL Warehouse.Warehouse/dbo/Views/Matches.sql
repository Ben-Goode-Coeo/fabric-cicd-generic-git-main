create   view Matches as 

select 
    t1.Noise n1
    ,t2.Noise n2
from [Demo Warehouse Table] t1
join [Demo Warehouse Table 2] t2 on t1.ID = t2.ID
or t1.Noise = t2.Noise

GO