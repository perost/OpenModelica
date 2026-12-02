// name: ExpandableConnectorArray7
// keywords: expandable connector
// status: correct
//

expandable connector EC
  Real ri;
  Real ri2;
end EC;

connector RealInput = input Real;

model M
  EC ec;
end M;

model ExpandableConnectorArray7
  M m[2];
  RealInput ri;
equation
  connect(m[1].ec.ri, ri);
  connect(m[2].ec.ri2, ri);
end ExpandableConnectorArray7;

// Result:
// class ExpandableConnectorArray7
//   Real m[1].ec.ri;
//   Real m[2].ec.ri2;
//   input Real ri;
// equation
//   m[2].ec.ri2 = ri;
//   m[2].ec.ri2 = m[1].ec.ri;
// end ExpandableConnectorArray7;
// endResult
