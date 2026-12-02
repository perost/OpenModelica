// name: ExpandableConnectorNonDecl5
// keywords: expandable connector
// status: incorrect
//
//

expandable connector EC
  Real x;
end EC;

model ExpandableConnectorNonDecl5
  EC ec1, ec2;
equation
  connect(ec1.x, ec2.x);
end ExpandableConnectorNonDecl5;

// Result:
// Error processing file: ExpandableConnectorNonDecl5.mo
// [flattening/modelica/expandable/ExpandableConnectorNonDecl5.mo:14:3-14:24:writable] Error: Cannot connect undeclared connectors ec1.x with ec2.x. At least one of them must be declared.
//
// # Error encountered! Exiting...
// # Please check the error message and the flags.
//
// Execution failed!
// endResult
