/*
 * This file is part of OpenModelica.
 *
 * Copyright (c) 1998-2026, Open Source Modelica Consortium (OSMC),
 * c/o Linköpings universitet, Department of Computer and Information Science,
 * SE-58183 Linköping, Sweden.
 *
 * All rights reserved.
 *
 * THIS PROGRAM IS PROVIDED UNDER THE TERMS OF AGPL VERSION 3 LICENSE OR
 * THIS OSMC PUBLIC LICENSE (OSMC-PL) VERSION 1.8.
 * ANY USE, REPRODUCTION OR DISTRIBUTION OF THIS PROGRAM CONSTITUTES
 * RECIPIENT'S ACCEPTANCE OF THE OSMC PUBLIC LICENSE OR THE GNU AGPL
 * VERSION 3, ACCORDING TO RECIPIENTS CHOICE.
 *
 * The OpenModelica software and the OSMC (Open Source Modelica Consortium)
 * Public License (OSMC-PL) are obtained from OSMC, either from the above
 * address, from the URLs:
 * http://www.openmodelica.org or
 * https://github.com/OpenModelica/ or
 * http://www.ida.liu.se/projects/OpenModelica,
 * and in the OpenModelica distribution.
 *
 * GNU AGPL version 3 is obtained from:
 * https://www.gnu.org/licenses/licenses.html#GPL
 *
 * This program is distributed WITHOUT ANY WARRANTY; without
 * even the implied warranty of MERCHANTABILITY or FITNESS
 * FOR A PARTICULAR PURPOSE, EXCEPT AS EXPRESSLY SET FORTH
 * IN THE BY RECIPIENT SELECTED SUBSIDIARY LICENSE CONDITIONS OF OSMC-PL.
 *
 * See the full OSMC Public License conditions for more details.
 *
 */

encapsulated package NFExpandableConnectors

public
import FlatModel = NFFlatModel;
import Connections = NFConnections;

protected
import Array;
import Binding = NFBinding;
import ComplexType = NFComplexType;
import ComponentRef = NFComponentRef;
import Connection = NFConnection;
import ConnectionSets = NFConnectionSets.ConnectionSets;
import Connector = NFConnector;
import ElementSource;
import Error;
import Expression = NFExpression;
import MetaModelica.Dangerous.listReverseInPlace;
import Class = NFClass;
import NFClassTree.ClassTree;
import Component = NFComponent;
import Mutable;
import NFInstNode.InstNode;
import NFInstNode.ScopeRef;
import NFPrefixes.{ConnectorType, Visibility, Variability};
import Subscript = NFSubscript;
import NFTypeCheck.MatchKind;
import TypeCheck = NFTypeCheck;
import Type = NFType;
import Typing = NFTyping;
import UnorderedSet;
import Util;
import Variable = NFVariable;

uniontype ConnectorNode
  record EXPANDABLE
    InstNode node;
    list<Subscript> subscripts;
    UnorderedMap<String, ConnectorNode> elements;
    Mutable<Boolean> present;
  end EXPANDABLE;

  record ELEMENT
    InstNode node;
    Mutable<Boolean> present;
    Boolean virtual;
  end ELEMENT;
end ConnectorNode;

public
function elaborate
  input output FlatModel flatModel;
  input output Connections connections;
protected
  list<Connection> expandable_conns, undeclared_conns, conns;
  list<Variable> vars;
  ConnectionSets.Sets csets;
  array<list<Connector>> csets_array;
  UnorderedMap<ComponentRef, ConnectorNode> exp_connectors;
algorithm
  // Sort the connections based on whether they involve expandable connectors,
  // undeclared/potentially present connectors, or only normal connectors.
  (expandable_conns, undeclared_conns, conns) := sortConnections(connections.connections);

  // Don't do anything if there aren't any connections involving expandable
  // connectors in the model.
  if listEmpty(expandable_conns) and listEmpty(undeclared_conns) then
    return;
  end if;

  // Use both the variables in the flat model and the connection to create connector nodes.
  // There won't be any variables referencing empty expandable connectors, and all expandable
  // connectors might not be connected, so both are needed to catch everything.
  exp_connectors := UnorderedMap.new<ConnectorNode>(ComponentRef.hash, ComponentRef.isEqual);
  for v in flatModel.variables loop
    addExpandableNodeFromVar(v, exp_connectors);
  end for;

  for c in expandable_conns loop
    addExpandableNodesFromConnection(c, exp_connectors);
  end for;

  for c in undeclared_conns loop
    addExpandableNodesFromConnection(c, exp_connectors);
  end for;

  // Go through the connections involving undeclared or potentially present variables and
  // augment the expandable connectors as needed.
  for c in undeclared_conns loop
    elaborateUndeclaredConnection(c, exp_connectors);
  end for;

  // Go through the connections between expandable connectors and add missing variables to
  // them until all connected expandable connectors have the same variables.
  elaborateExpandableConnections(expandable_conns, exp_connectors);

  //dumpConnectorTable(exp_connectors);

  // Remove the potentially present attribute from variables that are actually present.
  flatModel.variables := list(updatePotentiallyPresentVariable(v, exp_connectors) for v in flatModel.variables);
  // Add any virtual variables that were generated to the flat model.
  flatModel.variables := listAppend(createVirtualVariables(exp_connectors), flatModel.variables);

//  // Create a graph from the connections. Expandable connectors connect to
//  // expandable connectors, while undeclared/potentially present connectors connect
//  // to the expandable connector they belong to.
//  csets := ConnectionSets.emptySets(listLength(expandable_conns) + listLength(undeclared_conns));
//  csets := addExpandableConnectorsToSets(expandable_conns, csets);
//  (undeclared_conns, csets) := List.mapFold(undeclared_conns, addExpandableConnectorElementToSets, csets);
//
//  // Extract the sets of connected connectors.
//  csets_array := ConnectionSets.extractSets(csets);
//
//  //for set in csets_array loop
//  //  print("Expandable connection set:\n");
//  //  print(List.toString(set, Connector.toString, "", "{", ", ", "}", true) + "\n");
//  //end for;
//
//  // Augment the expandable connectors with the necessary elements, mark
//  // connected potentially present variables as present, and add the
//  // created variables to the flat model.
//  vars := flatModel.variables;
//  for set in csets_array loop
//    vars := elaborateExpandableSet(set, vars);
//  end for;
//
//  // Update the connections and put them back in the list of connections.
//  conns := List.fold(undeclared_conns, updateUndeclaredConnection, conns);
//  conns := List.fold(expandable_conns, updateExpandableConnection, conns);
//  connections.connections := conns;
//
//  // Update the attributes of potentially present variables so that they have
//  // the same attributes as their node. Their connector type will have changed
//  // if they've been marked as present.
//  vars := list(updatePotentiallyPresentVariable(v) for v in vars);
//  flatModel.variables := vars;
end elaborate;

protected

function sortConnections
  "Sorts the connections into different categories of connectors based on
   whether they involve expandable connectors, undeclared/potentially present
   connector, or only normal connectors."
  input list<Connection> conns;
  output list<Connection> expandableConnections = {};
  output list<Connection> undeclaredConnections = {};
  output list<Connection> normalConnections = {};
protected
  Connector c1, c2;
  Boolean is_undeclared1, is_undeclared2, is_expandable1, is_expandable2;
algorithm
  for conn in conns loop
    Connection.CONNECTION(lhs = c1, rhs = c2) := conn;

    is_undeclared1 := Connector.isUndeclared(c1) or Connector.isPotentiallyPresent(c1);
    is_undeclared2 := Connector.isUndeclared(c2) or Connector.isPotentiallyPresent(c2);
    is_expandable1 := Connector.isExpandable(c1);
    is_expandable2 := Connector.isExpandable(c2);

    if is_expandable1 or is_expandable2 then
      if is_expandable1 and is_expandable2 then
        expandableConnections := conn :: expandableConnections;
      else
        // An expandable connector may only connect to another expandable connector.
        Error.addSourceMessageAndFail(Error.EXPANDABLE_NON_EXPANDABLE_CONNECTION,
          {Connector.toString(if is_expandable1 then c1 else c2),
           Connector.toString(if is_expandable1 then c2 else c1)},
          Connector.getInfo(c1));
      end if;
    elseif is_undeclared1 or is_undeclared2 then
      if is_undeclared1 and is_undeclared2 then
        // Both sides can't be undeclared, one must be a declared component.
        Error.addSourceMessageAndFail(Error.UNDECLARED_CONNECTION,
          {Connector.toString(c1), Connector.toString(c2)}, Connector.getInfo(c1));
      else
        undeclaredConnections := conn :: undeclaredConnections;
      end if;
    else
      normalConnections := conn :: normalConnections;
    end if;
  end for;

  normalConnections := listReverseInPlace(normalConnections);
end sortConnections;

//function addExpandableConnectorsToSets
//  input list<Connection> conns;
//  input output ConnectionSets.Sets csets;
//protected
//  Connector c1, c2;
//algorithm
//  for conn in conns loop
//    Connection.CONNECTION(lhs = c1, rhs = c2) := conn;
//    csets := addConnectionToSets(c1, c2, csets);
//    csets := addNestedExpandableConnectorsToSets(c1, c2, csets);
//  end for;
//end addExpandableConnectorsToSets;
//
//function addNestedExpandableConnectorsToSets
//  input Connector c1;
//  input Connector c2;
//  input output ConnectionSets.Sets csets;
//protected
//  list<Connector> ecl1, ecl2;
//  Option<Connector> oec;
//  list<Connection> conns = {};
//algorithm
//  ecl1 := getExpandableConnectorsInConnector(c1);
//  ecl2 := getExpandableConnectorsInConnector(c2);
//
//  if listEmpty(ecl1) and listEmpty(ecl2) then
//    return;
//  end if;
//
//  for ec1 in ecl1 loop
//    (ecl2, oec) := List.deleteMemberOnTrue(ec1, ecl2, Connector.isNodeNameEqual);
//
//    if isSome(oec) then
//      conns := Connection.CONNECTION(ec1, Util.getOption(oec)) :: conns;
//    end if;
//  end for;
//
//  csets := addExpandableConnectorsToSets(conns, csets);
//end addNestedExpandableConnectorsToSets;
//
//function getExpandableConnectorsInConnector
//  input Connector c1;
//  output list<Connector> ecl;
//protected
//  list<ScopeRef> nodes;
//  InstNode n;
//  ComponentRef par_name, name;
//  Type ty;
//algorithm
//  ecl := match c1
//    case Connector.CONNECTOR(name = par_name, ty = Type.COMPLEX(
//        complexTy = ComplexType.EXPANDABLE_CONNECTOR(expandableConnectors = nodes)))
//      algorithm
//        ecl := {};
//
//        for n_ref in nodes loop
//          n := InstNode.borrow(n_ref);
//          ty := InstNode.getType(n);
//          name := ComponentRef.prefixCref(n, ty, {}, par_name);
//          ecl := Connector.fromCref(name, ty, ElementSource.createElementSource(InstNode.info(n))) :: ecl;
//        end for;
//      then
//        ecl;
//
//    else {};
//  end match;
//end getExpandableConnectorsInConnector;
//
//function addExpandableConnectorElementToSets
//  input output Connection conn;
//  input output ConnectionSets.Sets csets;
//protected
//  Connector c1, c2, c, ec;
//algorithm
//  Connection.CONNECTION(lhs = c1, rhs = c2) := conn;
//
//  // Figure out which connector to add, and create a virtual connector if necessary.
//  if ConnectorType.isUndeclared(c1.cty) then
//    c1 := makeVirtualConnector(c1, c2);
//    conn := Connection.CONNECTION(c1, c2);
//    c := c1;
//  elseif ConnectorType.isUndeclared(c2.cty) then
//    c2 := makeVirtualConnector(c2, c1);
//    conn := Connection.CONNECTION(c1, c2);
//    c := c2;
//  else
//    c := if ConnectorType.isPotentiallyPresent(c1.cty) then c1 else c2;
//  end if;
//
//  // Create a parent connector for the undeclared/potentially present connector, i.e. the expandable
//  // connector it should be added to. The type here is wrong, but it doesn't matter.
//  ec := Connector.CONNECTOR(ComponentRef.rest(c.name), c.ty, c.face, ConnectorType.EXPANDABLE, c.source);
//
//  // Add a connection between the undeclared/potentially present connector and the expandable connector.
//  csets := addConnectionToSets(c, ec, csets);
//end addExpandableConnectorElementToSets;
//
//function addConnectionToSets
//  input Connector c1;
//  input Connector c2;
//  input output ConnectionSets.Sets csets;
//algorithm
//  // The connection sets are not used to represent actual connections here, only
//  // to keep track of which expandable connectors that are associated. So to
//  // make sure we only get one instance of each expandable connector in the sets
//  // we make sure the face of all the connectors we add is the same.
//  csets := ConnectionSets.merge(Connector.setOutside(c1), Connector.setOutside(c2), csets);
//end addConnectionToSets;
//
//function makeVirtualConnector
//  input Connector virtualConnector;
//  input Connector normalConnector;
//  output Connector newConnector;
//protected
//  ComponentRef virtual_cref, normal_cref;
//  Type ty;
//  InstNode node;
//algorithm
//  virtual_cref := virtualConnector.name;
//  normal_cref := normalConnector.name;
//  ty := normalConnector.ty;
//
//  // TODO: Update the virtual connector with the created node.
//  node := ComponentRef.node(normal_cref);
//  node := InstNode.clone(node);
//  node := InstNode.rename(ComponentRef.firstName(virtual_cref), node);
//  node := InstNode.setParent(ComponentRef.node(ComponentRef.rest(virtual_cref)), node);
//  node := InstNode.componentApply(node, Component.setType, ty);
//  virtual_cref := ComponentRef.prefixCref(node, ty, {}, ComponentRef.rest(virtual_cref));
//  // TODO: This needs more work, the new connector might be a complex connector.
//  newConnector := Connector.CONNECTOR(virtual_cref, ty, virtualConnector.face,
//    virtualConnector.cty, virtualConnector.source);
//end makeVirtualConnector;
//
//function elaborateExpandableSet
//  input list<Connector> set;
//  input output list<Variable> vars;
//protected
//  UnorderedSet<Connector> exp_set;
//  list<Connector> exp_conns = {}, exp_set_lst;
//algorithm
//  exp_set := UnorderedSet.new(hashConnector, Connector.isNodeNameEqual);
//
//  for c in set loop
//    if ConnectorType.isExpandable(c.cty) then
//      exp_conns := c :: exp_conns;
//    elseif ConnectorType.isUndeclared(c.cty) or ConnectorType.isPotentiallyPresent(c.cty) then
//      UnorderedSet.add(c, exp_set);
//    end if;
//  end for;
//
//  exp_set_lst := UnorderedSet.toList(exp_set);
//
//  for ec in exp_conns loop
//    vars := augmentExpandableConnector(ec, exp_set_lst, vars);
//  end for;
//end elaborateExpandableSet;
//
//function markComponentPresent
//  input InstNode node;
//protected
//  Component comp;
//  ConnectorType.Type cty;
//  Class cls;
//algorithm
//  comp := InstNode.component(node);
//  cty := Component.connectorType(comp);
//
//  if ConnectorType.isPotentiallyPresent(cty) then
//    cty := ConnectorType.setPresent(cty);
//    comp := Component.setConnectorType(cty, comp);
//    InstNode.updateComponent(comp, node);
//
//    // Also mark the component's children as present.
//    if Type.isComplex(Component.getType(comp)) then
//      cls := InstNode.getClass(Component.classInstance(comp));
//      ClassTree.applyComponents(Class.classTree(cls), markComponentPresent);
//    end if;
//  end if;
//end markComponentPresent;
//
//function augmentExpandableConnector
//  input Connector conn;
//  input list<Connector> expandableSet;
//  input output list<Variable> vars;
//protected
//  ComponentRef exp_name, elem_name;
//  InstNode exp_node, comp_node, cls_node, node;
//  Class cls;
//  ClassTree cls_tree;
//  list<InstNode> nodes = {};
//  Type ty;
//  ComplexType complex_ty;
//algorithm
//  exp_name := Connector.name(conn);
//  exp_node := ComponentRef.node(exp_name);
//
//  if InstNode.isName(exp_node) then
//    Error.addInternalError(
//      "Augmenting a virtual element in an expandable connector is not yet supported.",
//      Connector.getInfo(conn));
//    fail();
//  end if;
//
//  cls_node := InstNode.classScope(exp_node);
//  cls_node := InstNode.clone(cls_node);
//  cls := InstNode.getClass(cls_node);
//  cls_tree := Class.classTree(cls);
//
//  // Go through the union of elements the expandable connector should have.
//  for c in expandableSet loop
//    elem_name := Connector.name(c);
//    node := ComponentRef.node(elem_name);
//
//    try
//      comp_node := ClassTree.lookupElement(InstNode.name(node), cls_tree);
//    else
//      comp_node := InstNode.EMPTY_NODE();
//    end try;
//
//    if InstNode.isEmpty(comp_node) then
//      // If the element doesn't already exist, add it to the list of elements to be
//      // added to the connector.
//      nodes := node :: nodes;
//      ty := InstNode.getType(node);
//      elem_name := ComponentRef.prefixCref(node, ty, {}, exp_name);
//      vars := createVirtualVariables(elem_name, ty, ElementSource.getInfo(c.source), vars);
//    else
//      comp_node := InstNode.resolveInner(comp_node);
//
//      if InstNode.isComponent(comp_node) then
//        // If the element already exists and is a potentially present component,
//        // change it to be present.
//        markComponentPresent(comp_node);
//      else
//        Error.addInternalError(getInstanceName() + " got non-component element", sourceInfo());
//      end if;
//    end if;
//  end for;
//
//  if not listEmpty(nodes) then
//    cls_tree := ClassTree.addElementsToFlatTree(nodes, cls_tree);
//  end if;
//
//  cls := Class.setClassTree(cls_tree, cls);
//
//  // Create a normal non-expandable complex type for the augmented expandable
//  // connector. Elements that are still only potentially present are undefined,
//  // MLS 3.7 section 9.1.3.
//  complex_ty := Typing.makeConnectorType(cls_tree, isExpandable = false, onlyPresent = true);
//  ty := Type.COMPLEX(InstNode.identityCell(cls_node), complex_ty);
//  ty := Type.liftArrayLeftList(ty, Type.arrayDims(InstNode.getType(exp_node)));
//  cls := Class.setType(ty, cls);
//  InstNode.updateClass(cls, cls_node);
//  InstNode.componentApply(exp_node, Component.setType, ty);
//end augmentExpandableConnector;
//
//function createVirtualVariables
//  input ComponentRef connectorName;
//  input Type connectorType;
//  input SourceInfo info;
//  input output list<Variable> vars;
//protected
//  Variable var;
//  ComponentRef name;
//  Type ty;
//algorithm
//  if Type.isComplex(connectorType) then
//    for comp in Type.complexComponents(connectorType) loop
//      ty := InstNode.getType(comp);
//      name := ComponentRef.prefixCref(comp, ty, {}, connectorName);
//      vars := createVirtualVariables(name, ty, info, vars);
//    end for;
//  else
//    var := Variable.VARIABLE(connectorName, connectorType, NFBinding.EMPTY_BINDING,
//      Visibility.PUBLIC, NFAttributes.AUGMENTED_ATTR, {}, {},
//      SCode.COMMENT(NONE(), SOME("variable added to expandable connector")),
//      info, NFBackendExtension.DUMMY_BACKEND_INFO);
//    vars := var :: vars;
//  end if;
//end createVirtualVariables;
//
//function updateUndeclaredConnection
//  input Connection conn;
//  input output list<Connection> conns;
//algorithm
//  conns := conn :: conns;
//end updateUndeclaredConnection;
//
//function updateExpandableConnection
//  input Connection conn;
//  input output list<Connection> conns;
//protected
//  Connector c1, c2;
//  Type ty1, ty2;
//  MatchKind mk;
//  Expression e1, e2;
//algorithm
//  Connection.CONNECTION(lhs = c1, rhs = c2) := conn;
//  (c1, ty1) := updateExpandableConnector(c1);
//  (c2, ty2) := updateExpandableConnector(c2);
//
//  // Check that the types match now that the connectors have been augmented.
//  e1 := Expression.CREF(ty1, Connector.name(c1));
//  e2 := Expression.CREF(ty2, Connector.name(c2));
//  (_, _, _, mk) := TypeCheck.matchExpressions(e1, ty1, e2, ty2, NFTypeCheck.ALLOW_UNKNOWN);
//
//  if TypeCheck.isIncompatibleMatch(mk) then
//    Error.addSourceMessageAndFail(Error.CONNECT_TYPE_MISMATCH,
//      {Expression.toString(e1), Expression.toString(e2)}, Connector.getInfo(c1));
//  end if;
//
//  conns := Connection.CONNECTION(c1, c2) :: conns;
//end updateExpandableConnection;
//
//function updateExpandableConnector
//  input output Connector conn;
//        output Type ty;
//protected
//  ComponentRef name;
//algorithm
//  Connector.CONNECTOR(name = name, ty = ty) := conn;
//  name := ComponentRef.updateNodeType(name);
//  ty := Type.setArrayElementType(ty, Type.arrayElementType(ComponentRef.nodeType(name)));
//  conn := Connector.CONNECTOR(name, ty, conn.face, conn.cty, conn.source);
//end updateExpandableConnector;

//function updatePotentiallyPresentVariable
//  input output Variable var;
//algorithm
//  if ConnectorType.isPotentiallyPresent(var.attributes.connectorType) then
//    var.attributes := Component.getAttributes(InstNode.component(ComponentRef.node(var.name)));
//  end if;
//end updatePotentiallyPresentVariable;

//function hashConnector
//  input Connector conn;
//  output Integer res;
//algorithm
//  res := stringHashDjb2(ComponentRef.firstName(conn.name));
//end hashConnector;

function addExpandableNodeFromVar
  "Adds connector nodes for a variable to the expandable connector table if the
   variable is an undeclared or potentially present variable, otherwise does
   nothing."
  input Variable var;
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
protected
  ConnectorType.Type cty = var.attributes.connectorType;
algorithm
  if ConnectorType.isPotentiallyPresent(cty) or ConnectorType.isUndeclared(cty) then
    addExpandableNodeFromCref(ComponentRef.rest(var.name), expConnectors);
  end if;
end addExpandableNodeFromVar;

function addExpandableNodesFromConnection
  "Adds connector nodes for the connectors in the given connection to the
   expandable connector table."
  input Connection conn;
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
algorithm
  addExpandableNodeFromCref(conn.lhs.name, expConnectors);
  addExpandableNodeFromCref(conn.rhs.name, expConnectors);
end addExpandableNodesFromConnection;

function addExpandableNodeFromCref
  "Adds connector nodes for the given component reference to the expandable
   connector table."
  input ComponentRef cref;
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
protected
  ComponentRef cr = cref;
  Option<ComponentRef> exp_cref;
  InstNode node;
  UnorderedMap<String, ConnectorNode> elems;
  ClassTree tree;
  ConnectorNode cnode;
algorithm
  // Find the outermost expandable connector node in the component reference.
  while ComponentRef.isCref(cr) loop
    if InstNode.isExpandableConnector(ComponentRef.node(cr)) then
      exp_cref := SOME(cr);
    end if;

    cr := ComponentRef.rest(cr);
  end while;

  // If an expandable connector was found, add a node for it to the table.
  if isSome(exp_cref) then
    SOME(cr) := exp_cref;

    if not UnorderedMap.contains(cr, expConnectors) then
      cnode := makeExpandableConnectorNode(ComponentRef.node(cr), ComponentRef.getSubscripts(cr), true);
      UnorderedMap.add(cr, cnode, expConnectors);
    end if;
  end if;
end addExpandableNodeFromCref;

function makeExpandableConnectorNode
  "Creates a connector node for an expandable connector."
  input InstNode node;
  input list<Subscript> subscripts;
  input Boolean present;
  output ConnectorNode connectorNode;
protected
  ClassTree tree;
  UnorderedMap<String, ConnectorNode> elems;
algorithm
  tree := Class.classTree(InstNode.getClass(node));
  elems := UnorderedMap.new<ConnectorNode>(stringHashDjb2, stringEq);
  ClassTree.applyComponents(tree, function addElementNode(elements = elems));
  connectorNode := ConnectorNode.EXPANDABLE(node, subscripts, elems, Mutable.create(present));
end makeExpandableConnectorNode;

function addElementNode
  "Creates a connector node for an instance node that might or might not be an
   expandable connector."
  input InstNode node;
  input UnorderedMap<String, ConnectorNode> elements;
protected
  ConnectorNode cnode;
  Boolean present;
algorithm
  if InstNode.isExpandableConnector(node) then
    cnode := makeExpandableConnectorNode(node, {}, false);
  else
    // Constants/parameters are always present, other components are only potentially present.
    present := Component.variability(InstNode.component(node)) < Variability.DISCRETE;
    cnode := ConnectorNode.ELEMENT(node, Mutable.create(present), false);
  end if;

  UnorderedMap.add(InstNode.name(node), cnode, elements);
end addElementNode;

function elaborateUndeclaredConnection
  input Connection conn;
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
protected
  Connector exp_conn, other_conn;
  ConnectorNode cnode;
algorithm
  if Connector.isUndeclared(conn.lhs) or Connector.isPotentiallyPresent(conn.lhs) then
    Connection.CONNECTION(lhs = exp_conn, rhs = other_conn) := conn;
  else
    Connection.CONNECTION(lhs = other_conn, rhs = exp_conn) := conn;
  end if;

  if Connector.isUndeclared(exp_conn) then
    addVirtualConnectorToNode(exp_conn, other_conn, expConnectors);
  else
    cnode := lookupConnectorNode(exp_conn.name, expConnectors);
    markNodePresent(cnode);
  end if;
end elaborateUndeclaredConnection;

function addVirtualConnectorToNode
  input Connector undeclaredConnector;
  input Connector otherConnector;
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
protected
  ComponentRef undeclared_name, exp_name;
  ConnectorNode exp_cnode, virt_cnode;
  String name;
algorithm
  undeclared_name := undeclaredConnector.name;
  exp_name := ComponentRef.rest(undeclared_name);
  exp_cnode := lookupConnectorNode(exp_name, expConnectors);

  () := match exp_cnode
    case ConnectorNode.EXPANDABLE()
      algorithm
        virt_cnode := makeVirtualConnectorNode(undeclaredConnector, otherConnector);
        name := ComponentRef.firstName(undeclared_name);
        UnorderedMap.add(name, virt_cnode, exp_cnode.elements);
      then
        ();

    else
      algorithm
        Error.addInternalError(getInstanceName() + ": got non-expandable " +
          ComponentRef.toString(exp_name), sourceInfo());
      then
        fail();
  end match;
end addVirtualConnectorToNode;

function makeVirtualConnectorNode
  input Connector undeclaredConnector;
  input Connector otherConnector;
  output ConnectorNode connectorNode;
protected
  ComponentRef undeclared_name, other_name;
  Type ty;
  InstNode node;
algorithm
  undeclared_name := undeclaredConnector.name;
  other_name := otherConnector.name;
  ty := otherConnector.ty;

  node := ComponentRef.node(other_name);
  node := InstNode.clone(node);
  node := InstNode.rename(ComponentRef.firstName(undeclared_name), node);
  //node := InstNode.setParent(ComponentRef.node(ComponentRef.rest(undeclared_name)), node);
  node := InstNode.componentApply(node, Component.setType, ty);

  connectorNode := ConnectorNode.ELEMENT(node, Mutable.create(true), true);
end makeVirtualConnectorNode;

function elaborateExpandableConnections
  input list<Connection> expandableConnections;
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
protected
  ConnectorNode lhs_cnode, rhs_cnode;
  list<tuple<ConnectorNode, ConnectorNode>> connected_cnodes;
  Boolean changed_accum = true, changed;
algorithm
  for c in expandableConnections loop
    lhs_cnode := lookupConnectorNode(c.lhs.name, expConnectors);
    rhs_cnode := lookupConnectorNode(c.rhs.name, expConnectors);
    connected_cnodes := (lhs_cnode, rhs_cnode) :: connected_cnodes;
  end for;

  while changed_accum loop
    changed_accum := false;

    for t in connected_cnodes loop
      (lhs_cnode, rhs_cnode) := t;
      changed := elaborateExpandableConnection(lhs_cnode, rhs_cnode);
      changed_accum := changed or changed_accum;
    end for;
  end while;
end elaborateExpandableConnections;

function elaborateExpandableConnection
  input ConnectorNode lhsNode;
  input ConnectorNode rhsNode;
  output Boolean augmented;
protected
  UnorderedMap<String, ConnectorNode> lhs_elems, rhs_elems;
algorithm
  ConnectorNode.EXPANDABLE(elements = lhs_elems) := lhsNode;
  ConnectorNode.EXPANDABLE(elements = rhs_elems) := rhsNode;

  augmented := augmentExpandableSet(lhs_elems, rhs_elems);
  augmented := augmented or augmentExpandableSet(rhs_elems, lhs_elems);
end elaborateExpandableConnection;

function augmentExpandableSet
  input UnorderedMap<String, ConnectorNode> set1;
  input UnorderedMap<String, ConnectorNode> set2;
  output Boolean augmented = false;
protected
  String name;
  ConnectorNode cnode;
algorithm
  for t in UnorderedMap.toList(set2) loop
    (name, cnode) := t;

    if not UnorderedMap.contains(name, set1) then
      UnorderedMap.add(name, cnode, set1);
    end if;
  end for;
end augmentExpandableSet;

function lookupConnectorNode
  input ComponentRef name;
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
  output ConnectorNode connectorNode;
protected
  Option<ConnectorNode> opt_cnode;
algorithm
  opt_cnode := lookupConnectorNodeOpt(name, expConnectors);

  if isSome(opt_cnode) then
    SOME(connectorNode) := opt_cnode;
  else
    Error.addInternalError(getInstanceName() + " failed to find " +
      ComponentRef.toString(name), sourceInfo());
    fail();
  end if;
end lookupConnectorNode;

function lookupConnectorNodeOpt
  input ComponentRef name;
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
  output Option<ConnectorNode> connectorNode;
protected
  list<ComponentRef> names = {};
  ComponentRef cr = name;
algorithm
  while ComponentRef.isCref(cr) loop
    connectorNode := UnorderedMap.get(cr, expConnectors);

    if isSome(connectorNode) then
      if not listEmpty(names) then
        connectorNode := lookupConnectorNodeInNode(names, Util.getOption(connectorNode));
      end if;

      break;
    end if;

    names := ComponentRef.first(name) :: names;
    cr := ComponentRef.rest(cr);
  end while;
end lookupConnectorNodeOpt;

function lookupConnectorNodeInNode
  input list<ComponentRef> names;
  input ConnectorNode connectorNode;
  output Option<ConnectorNode> outConnectorNode;
protected
  ComponentRef name;
  list<ComponentRef> rest_names;
algorithm
  outConnectorNode := match connectorNode
    case ConnectorNode.EXPANDABLE()
      algorithm
        name :: rest_names := names;
        outConnectorNode := UnorderedMap.get(ComponentRef.firstName(name), connectorNode.elements);

        if isSome(outConnectorNode) and not listEmpty(rest_names) then
          outConnectorNode := lookupConnectorNodeInNode(rest_names, Util.getOption(outConnectorNode));
        end if;
      then
        outConnectorNode;

    else NONE();
  end match;
end lookupConnectorNodeInNode;

function isNodePresent
  input ConnectorNode connectorNode;
  output Boolean present;
algorithm
  present := match connectorNode
    case EXPANDABLE() then Mutable.access(connectorNode.present);
    case ELEMENT() then Mutable.access(connectorNode.present);
  end match;
end isNodePresent;

function markNodePresent
  input output ConnectorNode connectorNode;
algorithm
  () := match connectorNode
    case EXPANDABLE() algorithm Mutable.update(connectorNode.present, true); then ();
    case ELEMENT()    algorithm Mutable.update(connectorNode.present, true); then ();
  end match;
end markNodePresent;

function updatePotentiallyPresentVariable
  input output Variable var;
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
protected
  ConnectorNode cnode;
algorithm
  if Variable.isPotentiallyPresent(var) then
    cnode := lookupConnectorNode(var.name, expConnectors);

    if isNodePresent(cnode) then
      var := Variable.setPresent(var);
    end if;
  end if;
end updatePotentiallyPresentVariable;

function createVirtualVariables
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
  output list<Variable> variables = {};
protected
  ComponentRef cref;
  ConnectorNode cnode;
algorithm
  for t in UnorderedMap.toList(expConnectors) loop
    (cref, cnode) := t;
    variables := createVirtualVariables2(cnode, ComponentRef.rest(cref), variables);
  end for;

  variables := listReverseInPlace(variables);
end createVirtualVariables;

function createVirtualVariables2
  input ConnectorNode connectorNode;
  input ComponentRef prefix;
  input output list<Variable> variables;
protected
  InstNode node;
  UnorderedMap<String, ConnectorNode> elems;
  Type ty;
  list<Subscript> subs;
algorithm
  variables := match connectorNode
    case ConnectorNode.EXPANDABLE(node = node)
      algorithm
        cref := ComponentRef.prefixCref(node, InstNode.getType(node), connectorNode.subscripts, prefix);

        for c in UnorderedMap.valueList(connectorNode.elements) loop
          variables := createVirtualVariables2(c, cref, variables);
        end for;
      then
        variables;

    case ConnectorNode.ELEMENT(node = node, virtual = true)
      algorithm
        cref := ComponentRef.prefixCref(node, InstNode.getType(node), {}, prefix);
      then
        createVirtualVariable(cref, InstNode.getType(node), Absyn.dummyInfo, variables);

    else variables;
  end match;
end createVirtualVariables2;

function createVirtualVariable
  input ComponentRef connectorName;
  input Type connectorType;
  input SourceInfo info;
  input output list<Variable> vars;
protected
  Variable var;
  ComponentRef name;
  Type ty;
algorithm
  if Type.isComplex(connectorType) then
    for comp in Type.complexComponents(connectorType) loop
      ty := InstNode.getType(comp);
      name := ComponentRef.prefixCref(comp, ty, {}, connectorName);
      vars := createVirtualVariable(name, ty, info, vars);
    end for;
  else
    var := Variable.VARIABLE(connectorName, connectorType, NFBinding.EMPTY_BINDING,
      Visibility.PUBLIC, NFAttributes.AUGMENTED_ATTR, {}, {},
      SCode.COMMENT(NONE(), SOME("variable added to expandable connector")),
      info, NFBackendExtension.DUMMY_BACKEND_INFO);
    vars := var :: vars;
  end if;
end createVirtualVariable;

function dumpConnectorTable
  input UnorderedMap<ComponentRef, ConnectorNode> expConnectors;
protected
  ComponentRef cref;
  ConnectorNode cnode;
  String name;
algorithm
  for t in UnorderedMap.toList(expConnectors) loop
    (cref, cnode) := t;
    cref := ComponentRef.rest(cref);

    dumpConnectorNode(cnode, "", ComponentRef.toString(ComponentRef.rest(cref)));
  end for;
end dumpConnectorTable;

function dumpConnectorNode
  input ConnectorNode connectorNode;
  input String indent;
  input String prefix = "";
algorithm
  () := match connectorNode
    case ConnectorNode.EXPANDABLE()
      algorithm
        print(indent);
        print(if isNodePresent(connectorNode) then "present " else "not present ");
        print("expandable ");

        if not stringEmpty(prefix) then
          print(prefix);
          print(".");
        end if;

        print(InstNode.name(connectorNode.node));
        print("\n");

        for n in UnorderedMap.valueList(connectorNode.elements) loop
          dumpConnectorNode(n, indent + "  ");
        end for;
      then
        ();

    case ConnectorNode.ELEMENT()
      algorithm
        print(indent);
        print(if isNodePresent(connectorNode) then "present " else "not present ");

        if connectorNode.virtual then
          print("virtual ");
        end if;

        print(InstNode.name(connectorNode.node));
        print("\n");
      then
        ();
  end match;
end dumpConnectorNode;

annotation(__OpenModelica_Interface="nf_frontend");
end NFExpandableConnectors;
